package asyncdb

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	analyticsdb "FinanceHelperBackend/internal/analytics/infrastructure/postgres"
	"FinanceHelperBackend/internal/async"
	"FinanceHelperBackend/internal/async/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/platform/postgres"
)

func (s *Store) importPhase(ctx context.Context, event async.Event, phase string) error {
	err := s.q.SetImportPhase(ctx, dbgen.SetImportPhaseParams{
		Phase: phase, EventID: postgres.EntityID(event.ID), OwnerID: postgres.EntityID(event.OwnerID),
		BatchID: postgres.EntityID(event.AggregateID), Revision: event.Data.Revision,
	})
	if err != nil {
		return fmt.Errorf("record import delivery: %w", err)
	}
	return nil
}

func (s *Store) ImportHandoff(ctx context.Context, event async.Event, deadLettered bool) error {
	if deadLettered {
		return s.importPhase(ctx, event, "DEAD_LETTERED")
	}
	return s.importPhase(ctx, event, "WAITING")
}

func (s *Store) Apply(ctx context.Context, consumer string, event async.Event) error {
	if event.Validate() != nil || consumer != event.Queue() {
		return async.ErrPermanent
	}
	if (consumer == async.Imports && s.imports != nil) || (consumer == async.Forecasts && s.forecasts != nil) {
		row, err := s.q.ReadEvent(ctx, postgres.EntityID(event.ID))
		if errors.Is(err, pgx.ErrNoRows) {
			if _, check := s.q.LockOwner(ctx, postgres.EntityID(event.OwnerID)); errors.Is(check, pgx.ErrNoRows) {
				return nil
			}
			return async.ErrPermanent
		}
		if err != nil {
			return err
		}
		source, err := envelope(row)
		event.OccurredAt = event.OccurredAt.UTC()
		if err != nil || source != event {
			return async.ErrPermanent
		}
		if consumer == async.Forecasts {
			return s.forecasts(ctx, event)
		}
		if event.Type == "imports.batch.confirmed" {
			if err := s.importPhase(ctx, event, "RUNNING"); err != nil {
				return err
			}
		}
		return s.imports(ctx, event)
	}
	if consumer != async.Analytics && consumer != async.Scheduler && consumer != async.Notifications {
		return async.ErrPermanent
	}
	event.OccurredAt = event.OccurredAt.UTC()
	_, err := s.work.WithinIdempotent(ctx, func(ctx context.Context, tx pgx.Tx) (struct{}, error) {
		if err := s.applyEvent(ctx, tx, consumer, event); err != nil {
			return struct{}{}, err
		}
		if consumer == async.Scheduler && event.Data.Job == "daily" {
			return struct{}{}, analyticsdb.RegisterDaily(ctx, tx, event.ID)
		}
		return struct{}{}, nil
	})
	if err != nil {
		return err
	}
	if consumer == async.Analytics {
		return s.reports.Refresh(ctx, event.OwnerID)
	}
	if event.Data.Job == "hourly" {
		return s.notices.RefreshAll(ctx, time.Time{})
	}
	if event.Data.Job == "daily" {
		return s.reports.ResumeDaily(ctx, event.ID)
	}
	return nil
}

func (s *Store) applyEvent(ctx context.Context, tx pgx.Tx, consumer string, event async.Event) error {
	q := dbgen.New(tx)
	row, err := q.ReadEvent(ctx, postgres.EntityID(event.ID))
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return fmt.Errorf("read worker event: %w", err)
	}
	if errors.Is(err, pgx.ErrNoRows) && event.OwnerID == "" {
		return async.ErrPermanent
	}
	if err == nil {
		source, err := envelope(row)
		if event.Data.OperationID != "" && event.Data.AffectedFrom == "" {
			event.Data.AffectedFrom = source.Data.AffectedFrom
		}
		if err != nil || source != event {
			return async.ErrPermanent
		}
	}
	if event.OwnerID != "" {
		if _, err := q.LockOwner(ctx, postgres.EntityID(event.OwnerID)); errors.Is(err, pgx.ErrNoRows) {
			return nil
		} else if err != nil {
			return fmt.Errorf("lock event owner: %w", err)
		}
	}
	if !row.EventID.Valid {
		return async.ErrPermanent
	}
	n, err := q.RememberEvent(ctx, dbgen.RememberEventParams{
		Consumer: consumer, EventID: row.EventID, OwnerID: row.OwnerID,
	})
	if err != nil {
		return fmt.Errorf("save inbox: %w", err)
	}
	if n == 0 {
		return nil
	}
	if consumer == async.Notifications {
		return s.notices.Apply(ctx, tx, event)
	}
	if err := derive(ctx, q, row, event.Data); err != nil {
		return err
	}
	if event.Type == "debts.payment.confirmed" || event.Type == "planning.plan.approved" {
		return s.notices.Apply(ctx, tx, event)
	}
	return nil
}

func derive(ctx context.Context, q *dbgen.Queries, row dbgen.OutboxEvent, data async.Data) error {
	var n int64
	var err error
	switch row.EventType {
	case "planning.plan.approved":
		n, err = q.RecordApproval(ctx, dbgen.RecordApprovalParams{
			OwnerID: row.OwnerID, PlanID: row.AggregateID, Revision: data.Revision, EventID: row.EventID,
		})
	case "debts.payment.confirmed":
		n, err = q.RecordDebtPayment(ctx, dbgen.RecordDebtPaymentParams{
			OwnerID: row.OwnerID, PaymentID: row.AggregateID, Revision: data.Revision, EventID: row.EventID,
		})
	case "scheduler.tick":
		slot, parseErr := time.Parse(time.RFC3339, data.Slot)
		if parseErr != nil {
			return async.ErrPermanent
		}
		n, err = q.RecordOccurrence(ctx, dbgen.RecordOccurrenceParams{
			SlotID: row.AggregateID, Job: data.Job, SlotAt: pgtype.Timestamptz{Time: slot, Valid: true},
			EventID: row.EventID,
		})
	case "finance.ledger.committed":
		n, err = q.RecordLedgerFact(ctx, dbgen.RecordLedgerFactParams{
			OwnerID: row.OwnerID, CommandID: row.AggregateID, EventID: row.EventID,
		})
	default:
		n, err = q.ProjectOperation(ctx, dbgen.ProjectOperationParams{
			OwnerID: row.OwnerID, OperationID: row.AggregateID, Revision: data.Revision, EventID: row.EventID,
		})
		if err == nil && n == 0 {
			var stale bool
			stale, err = q.HasNewerRevision(ctx, dbgen.HasNewerRevisionParams{
				OwnerID: row.OwnerID, ID: row.AggregateID, Revision: data.Revision,
			})
			if stale {
				return nil
			}
		}
	}
	if err != nil {
		return fmt.Errorf("commit event effect: %w", err)
	}
	if n == 0 {
		return async.ErrPermanent
	}
	return nil
}
