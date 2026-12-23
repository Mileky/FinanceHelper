package asyncdb

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	analyticsdb "FinanceHelperBackend/internal/analytics/infrastructure/postgres"
	"FinanceHelperBackend/internal/async"
	"FinanceHelperBackend/internal/async/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/notifications"
	"FinanceHelperBackend/internal/platform/postgres"
)

type Store struct {
	notices   *notifications.Service
	reports   *analyticsdb.Store
	forecasts func(context.Context, async.Event) error
	imports   func(context.Context, async.Event) error
	q         *dbgen.Queries
	work      *postgres.UnitOfWork[pgx.Tx, struct{}]
}

func NewWithImports(pool *pgxpool.Pool, handle func(context.Context, async.Event) error) *Store {
	return NewWorker(pool, handle, notifications.New(pool), nil)
}

func NewWorker(pool *pgxpool.Pool, handle func(context.Context, async.Event) error, notices *notifications.Service, forecasts func(context.Context, async.Event) error) *Store {
	s := New(pool)
	s.notices = notices
	s.imports = handle
	s.forecasts = forecasts
	return s
}

func New(pool *pgxpool.Pool) *Store {
	return &Store{
		reports: analyticsdb.New(pool), notices: notifications.New(pool),
		q:    dbgen.New(pool),
		work: postgres.NewUnitOfWork[pgx.Tx, struct{}](pool, func(tx pgx.Tx) pgx.Tx { return tx }),
	}
}

func interval(d time.Duration) pgtype.Interval {
	return pgtype.Interval{Microseconds: d.Microseconds(), Valid: true}
}

func envelope(row dbgen.OutboxEvent) (async.Event, error) {
	e := async.Event{
		ID: row.EventID.String(), Type: row.EventType, Version: int(row.EventVersion),
		AggregateID: row.AggregateID.String(), OwnerID: row.OwnerID.String(),
		CorrelationID: row.CorrelationID.String(), OccurredAt: row.OccurredAt.Time.UTC(),
	}
	if json.Unmarshal(row.Payload, &e.Data) != nil || e.Validate() != nil {
		return async.Event{}, async.ErrPermanent
	}
	if e.Data.OperationID != "" && e.Data.AffectedFrom == "" {
		e.Data.AffectedFrom = e.Data.BusinessDate
	}
	return e, nil
}

func (s *Store) Event(ctx context.Context, id string) (async.Event, bool, error) {
	if !async.ValidID(id) {
		return async.Event{}, false, async.ErrPermanent
	}
	row, err := s.q.ReadEvent(ctx, postgres.EntityID(id))
	if errors.Is(err, pgx.ErrNoRows) {
		return async.Event{}, false, nil
	}
	if err != nil {
		return async.Event{}, false, fmt.Errorf("read outbox: %w", err)
	}
	e, err := envelope(row)
	return e, err == nil, err
}

func (s *Store) Claim(ctx context.Context, lease time.Duration) (async.Claim, bool, error) {
	if lease < time.Microsecond {
		return async.Claim{}, false, errors.New("invalid outbox lease")
	}
	row, err := s.q.ClaimEvent(ctx, interval(lease))
	if errors.Is(err, pgx.ErrNoRows) {
		return async.Claim{}, false, nil
	}
	if err != nil {
		return async.Claim{}, false, fmt.Errorf("claim outbox: %w", err)
	}
	claim := async.Claim{Token: row.LeaseToken.String(), Attempt: int(row.Attempts)}
	claim.Event, err = envelope(row)
	if err != nil {
		err = resolveLease(s.q.FailEvent(ctx, dbgen.FailEventParams{
			EventID: row.EventID, LeaseToken: row.LeaseToken, Terminal: true, Delay: interval(0), Reason: "invalid_event",
		}))
		if err != nil {
			return async.Claim{}, false, err
		}
		claim.Event = async.Event{ID: row.EventID.String(), CorrelationID: row.CorrelationID.String()}
		claim.Rejected = true
	}
	return claim, true, nil
}

func (s *Store) Published(ctx context.Context, claim async.Claim) error {
	return resolveLease(s.q.PublishEvent(ctx, dbgen.PublishEventParams{
		EventID: postgres.EntityID(claim.Event.ID), LeaseToken: postgres.EntityID(claim.Token),
	}))
}

func (s *Store) Failed(ctx context.Context, claim async.Claim, reason string, delay time.Duration, terminal bool) error {
	return resolveLease(s.q.FailEvent(ctx, dbgen.FailEventParams{
		EventID: postgres.EntityID(claim.Event.ID), LeaseToken: postgres.EntityID(claim.Token),
		Terminal: terminal, Delay: interval(delay), Reason: reason,
	}))
}

func resolveLease(changed int64, err error) error {
	if err != nil {
		return fmt.Errorf("finish outbox lease: %w", err)
	}
	if changed != 1 {
		return async.ErrLeaseLost
	}
	return nil
}
