package diagnostics

import (
	"context"
	"encoding/json"
	"errors"
	"regexp"

	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/async"
	"FinanceHelperBackend/internal/async/diagnostics/internal/dbgen"
)

type Broker interface {
	async.Publisher
	Take(context.Context, string, func(context.Context, async.Message) error) (bool, error)
}

var codePattern = regexp.MustCompile(`^[A-Za-z0-9_.-]{1,64}$`)

func ValidCode(s string) bool { return codePattern.MatchString(s) }

func (s *Service) Reset(ctx context.Context, eventID, actor, reason string) error {
	var id pgtype.UUID
	if !ValidCode(actor) || !ValidCode(reason) || !async.ValidID(eventID) || id.Scan(eventID) != nil {
		return async.ErrPermanent
	}
	_, err := s.q.ResetFailed(ctx, dbgen.ResetFailedParams{Actor: actor, Reason: reason, EventID: id})
	return err
}

func (s *Service) Replay(ctx context.Context, broker Broker, queue, actor, reason string, discardInvalid bool) (bool, error) {
	if !ValidCode(actor) || !ValidCode(reason) || !async.ActiveQueue(queue) {
		return false, async.ErrPermanent
	}
	return broker.Take(ctx, queue+".dlq", func(ctx context.Context, m async.Message) error {
		var id pgtype.UUID
		var event async.Event
		var recoverable bool
		if ref := reference(m); ref != "" {
			if err := id.Scan(ref); err != nil {
				return async.ErrPermanent
			}
			e, ok, err := s.store.Event(ctx, ref)
			if err != nil && !errors.Is(err, async.ErrPermanent) {
				return err
			}
			event, recoverable = e, ok && e.Queue() == queue
		}
		if discardInvalid == recoverable {
			return async.ErrPermanent
		}
		action := "replay"
		if discardInvalid {
			action = "discard_invalid"
		}
		audit, err := s.q.BeginReplay(ctx, dbgen.BeginReplayParams{Actor: actor, Reason: reason, Action: action, Queue: queue, EventID: id})
		if err != nil {
			return err
		}
		if recoverable {
			msg, err := event.Message()
			if err != nil {
				return err
			}
			if err := broker.Publish(ctx, "", queue, msg); err != nil {
				return err
			}
		}
		rows, err := s.q.FinishReplay(ctx, audit)
		if err != nil {
			return err
		}
		if rows != 1 {
			return async.ErrDelivery
		}
		return nil
	})
}

func reference(m async.Message) string {
	var d async.DeadLetter
	if m.Type != "delivery.failed" || len(m.Body) > async.MaxBody || json.Unmarshal(m.Body, &d) != nil ||
		!async.ValidID(d.EventID) || d.EventID != m.ID || d.FailedAt.IsZero() || d.Attempts < 1 ||
		(d.Reason != "invalid_event" && d.Reason != "attempts_exhausted") {
		return ""
	}
	return d.EventID
}
