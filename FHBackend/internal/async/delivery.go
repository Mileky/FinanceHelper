package async

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"math/rand/v2"
	"time"
)

type Store interface {
	Claim(context.Context, time.Duration) (Claim, bool, error)
	Published(context.Context, Claim) error
	Failed(context.Context, Claim, string, time.Duration, bool) error
	Apply(context.Context, string, Event) error
	ImportHandoff(ctx context.Context, event Event, deadLettered bool) error
}

type Publisher interface {
	Publish(context.Context, string, string, Message) error
}

type Recorder interface {
	Observe(context.Context, string, string, time.Duration) error
}

type Engine struct {
	Store                 Store
	Broker                Publisher
	Metrics               Recorder
	Log                   *slog.Logger
	Lease, PublishTimeout time.Duration
	MaxAttempts           int
}

func Backoff(attempt int) time.Duration {
	ceiling := min(30*time.Second, 500*time.Millisecond<<min(6, max(0, attempt-1)))
	return ceiling/2 + rand.N(ceiling/2)
}

func (e *Engine) observe(ctx context.Context, component, outcome string, m Message, start time.Time) {
	elapsed := time.Since(start)
	if e.Log != nil {
		level := slog.LevelWarn
		if outcome == "published" || outcome == "processed" {
			level = slog.LevelInfo
		}
		id, corr := "", ""
		if ValidID(m.ID) {
			id = m.ID
		}
		if ValidID(m.CorrelationID) {
			corr = m.CorrelationID
		}
		e.Log.Log(ctx, level, "event delivery", "component", component, "outcome", outcome, "event_id", id,
			"correlation_id", corr, "duration_ms", elapsed.Milliseconds())
	}
	if e.Metrics != nil {
		check, cancel := context.WithTimeout(ctx, time.Second)
		defer cancel()
		if err := e.Metrics.Observe(check, component, outcome, elapsed); err != nil && e.Log != nil {
			e.Log.WarnContext(ctx, "delivery metrics unavailable", "component", component)
		}
	}
}

func (e *Engine) send(ctx context.Context, exchange, key string, m Message) error {
	send, cancel := context.WithTimeout(ctx, e.PublishTimeout)
	defer cancel()
	return e.Broker.Publish(send, exchange, key, m)
}

func (e *Engine) SendOne(ctx context.Context) (bool, error) {
	start := time.Now()
	claim, ok, err := e.Store.Claim(ctx, e.Lease)
	if err != nil || !ok {
		return false, err
	}
	if claim.Rejected {
		e.observe(ctx, "outbox", "failed", Message{ID: claim.Event.ID, CorrelationID: claim.Event.CorrelationID}, start)
		return true, nil
	}
	m, err := claim.Event.Message()
	if err == nil {
		err = e.send(ctx, Exchange, claim.Event.Type, m)
	}
	if err == nil {
		if err = e.Store.Published(ctx, claim); err != nil {
			return true, err
		}
		e.observe(ctx, "outbox", "published", m, start)
		return true, nil
	}
	if ctx.Err() != nil {
		return true, ctx.Err()
	}
	terminal := claim.Attempt >= e.MaxAttempts || errors.Is(err, ErrPermanent)
	outcome, reason := "publish_retry", "unconfirmed"
	if terminal {
		outcome = "failed"
	}
	if errors.Is(err, ErrPermanent) {
		reason = "invalid_event"
	}
	if err := e.Store.Failed(ctx, claim, reason, Backoff(claim.Attempt), terminal); err != nil {
		return true, err
	}
	e.observe(ctx, "outbox", outcome, m, start)
	return true, ErrDelivery
}

type DeadLetter struct {
	EventID  string    `json:"event_id,omitempty"`
	Reason   string    `json:"reason"`
	Attempts int       `json:"attempts"`
	FailedAt time.Time `json:"failed_at"`
}

func deadLetter(m Message, reason string) Message {
	d := DeadLetter{Reason: reason, Attempts: min(100, max(0, m.Attempt)) + 1, FailedAt: time.Now().UTC()}
	if ValidID(m.ID) {
		d.EventID = m.ID
	}
	body, _ := json.Marshal(d)
	return Message{ID: d.EventID, Type: "delivery.failed", Body: body}
}

func (e *Engine) Handle(ctx context.Context, queue string, m Message) error {
	if !ActiveQueue(queue) {
		return ErrPermanent
	}
	start := time.Now()
	event, err := Decode(m)
	if err == nil && event.Queue() == queue {
		timeout := 10 * time.Second
		if queue == Forecasts {
			timeout = 15 * time.Second
		}
		if queue == Imports || (queue == Scheduler && event.Data.Job == "hourly") {
			timeout = 10 * time.Minute
		}
		work, cancel := context.WithTimeout(ctx, timeout)
		err = e.Store.Apply(work, queue, event)
		cancel()
		if err == nil {
			e.observe(ctx, queue, "processed", m, start)
			return nil
		}
	} else {
		err = ErrPermanent
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	var next Message
	key, outcome := queue+".dlq", "dlq"
	switch {
	case errors.Is(err, ErrPermanent):
		next = deadLetter(m, "invalid_event")
	case m.Attempt >= e.MaxAttempts-1:
		next = deadLetter(m, "attempts_exhausted")
	default:
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(Backoff(m.Attempt + 1)):
		}
		next, err = event.Message()
		if err != nil {
			return err
		}
		next.Attempt = m.Attempt + 1
		key, outcome = queue, "retry"
	}
	if err := e.send(ctx, "", key, next); err != nil {
		e.observe(ctx, queue, "transport_error", m, start)
		return ErrDelivery
	}
	if queue == Imports && event.Type == "imports.batch.confirmed" {
		if err := e.Store.ImportHandoff(ctx, event, outcome == "dlq"); err != nil {
			e.observe(ctx, queue, "transport_error", m, start)
			return err
		}
	}
	e.observe(ctx, queue, outcome, m, start)
	return nil
}
