package bootstrap

import (
	"context"
	"log/slog"
	"sync"
	"time"

	"github.com/prometheus/client_golang/prometheus"

	"FinanceHelperBackend/internal/identity/application"
)

type localMailbox interface {
	Send(ctx context.Context, email string, purpose application.Purpose, token string) error
}

type letter struct {
	email     string
	purpose   application.Purpose
	token     string
	expiresAt time.Time
}

type mailQueue struct {
	mailbox  localMailbox
	logger   *slog.Logger
	failures *prometheus.CounterVec
	pending  chan letter
	done     chan struct{}
	cancel   context.CancelFunc
	mu       sync.Mutex
	stopped  bool
}

func newMailQueue(mailbox localMailbox, logger *slog.Logger) *mailQueue {
	failures := prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "finance_mailpit_capture_failures_total",
		Help: "Local messages lost or not confirmed by Mailpit, by final reason.",
	}, []string{"reason"})
	for _, reason := range []string{"queue_full", "capture_failed", "expired", "shutdown"} {
		failures.WithLabelValues(reason)
	}
	return &mailQueue{mailbox: mailbox, logger: logger, failures: failures, pending: make(chan letter, 64), done: make(chan struct{})}
}

func (q *mailQueue) failed(reason string) {
	q.failures.WithLabelValues(reason).Inc()
	q.logger.Warn("mailpit_" + reason)
}

func (q *mailQueue) Enqueue(email string, purpose application.Purpose, token string, expiresAt time.Time) {
	q.mu.Lock()
	if q.stopped {
		q.mu.Unlock()
		q.failed("shutdown")
		return
	}
	select {
	case q.pending <- letter{email: email, purpose: purpose, token: token, expiresAt: expiresAt}:
		q.mu.Unlock()
	default:
		q.mu.Unlock()
		q.failed("queue_full")
	}
}

func (q *mailQueue) start(parent context.Context) {
	ctx, cancel := context.WithCancel(context.WithoutCancel(parent))
	q.cancel = cancel
	go func() {
		defer close(q.done)
		for msg := range q.pending {
			q.capture(ctx, msg)
		}
	}()
}

func (q *mailQueue) capture(ctx context.Context, msg letter) {
	send, cancel := context.WithDeadline(ctx, msg.expiresAt)
	defer cancel()
	if send.Err() == nil && q.mailbox.Send(send, msg.email, msg.purpose, msg.token) == nil {
		return
	}
	switch {
	case ctx.Err() != nil:
		q.failed("shutdown")
	case send.Err() != nil:
		q.failed("expired")
	default:
		q.failed("capture_failed")
	}
}

func (q *mailQueue) stop(timeout time.Duration) {
	q.mu.Lock()
	q.stopped = true
	close(q.pending)
	q.mu.Unlock()
	defer q.cancel()
	timer := time.NewTimer(timeout)
	defer timer.Stop()
	select {
	case <-q.done:
	case <-timer.C:
		q.cancel()
		<-q.done
	}
}
