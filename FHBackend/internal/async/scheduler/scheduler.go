package scheduler

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/async/scheduler/internal/dbgen"
	calendarapp "FinanceHelperBackend/internal/calendar/application"
	calendardb "FinanceHelperBackend/internal/calendar/infrastructure/postgres"
	"FinanceHelperBackend/internal/planning/application/budgets"
	budgetdb "FinanceHelperBackend/internal/planning/infrastructure/postgres/budgets"
	"FinanceHelperBackend/internal/platform/postgres"
)

type Slot struct {
	Job               string    `json:"job"`
	Slot              time.Time `json:"slot"`
	BudgetRangeErrors int       `json:"budget_range_errors,omitempty"`
}

type Scheduler struct {
	register *postgres.UnitOfWork[*dbgen.Queries, []Slot]
	run      *postgres.UnitOfWork[stores, int]
	jobs     *dbgen.Queries
	leadDays int32
}

type stores struct {
	slots    *dbgen.Queries
	calendar calendarapp.Store
	budgets  budgets.Store
}

func New(pool *pgxpool.Pool) *Scheduler {
	return NewWithDebtReminders(pool, 0)
}

func NewWithDebtReminders(pool *pgxpool.Pool, leadDays int32) *Scheduler {
	register := postgres.NewUnitOfWork[*dbgen.Queries, []Slot](pool, func(tx pgx.Tx) *dbgen.Queries { return dbgen.New(tx) })
	run := postgres.NewUnitOfWork[stores, int](pool, func(tx pgx.Tx) stores {
		return stores{slots: dbgen.New(tx), calendar: calendardb.New(tx), budgets: budgetdb.New(tx)}
	})
	return &Scheduler{register: register, run: run, jobs: dbgen.New(pool), leadDays: leadDays}
}

func due(at time.Time) ([]Slot, error) {
	utc := at.UTC()
	day := utc.Truncate(24 * time.Hour)
	if day.IsZero() || utc.Year() < 1 || utc.Year() > 9999 {
		return nil, errors.New("scheduler time is outside the UTC event format")
	}
	return []Slot{
		{Job: "hourly", Slot: utc.Truncate(time.Hour)},
		{Job: "daily", Slot: day},
	}, nil
}

func (s *Scheduler) Tick(ctx context.Context, at time.Time, dryRun bool) ([]Slot, error) {
	return s.tick(ctx, at, dryRun, false)
}

func (s *Scheduler) RunOnce(ctx context.Context, at time.Time) ([]Slot, error) {
	return s.tick(ctx, at, false, true)
}

func (s *Scheduler) tick(ctx context.Context, at time.Time, dryRun, manual bool) ([]Slot, error) {
	candidates, err := due(at)
	if err != nil {
		return nil, err
	}
	slots, err := s.register.WithinIdempotent(ctx, func(ctx context.Context, q *dbgen.Queries) ([]Slot, error) {
		if err := q.LockScheduler(ctx); err != nil {
			return nil, err
		}
		slots := make([]Slot, 0, len(candidates))
		for _, slot := range candidates {
			fresh, err := schedule(ctx, q, slot, dryRun)
			if err != nil {
				return nil, err
			}
			if !fresh {
				continue
			}
			if slot.Job == "hourly" && !dryRun {
				if err := q.EnqueueHourly(ctx, dbgen.EnqueueHourlyParams{
					SlotAt: pgtype.Timestamptz{Time: slot.Slot, Valid: true},
					RunAt:  pgtype.Timestamptz{Time: at, Valid: true},
				}); err != nil {
					return nil, err
				}
			}
			slots = append(slots, slot)
		}
		return slots, nil
	})
	if err != nil || dryRun {
		return slots, err
	}
	skipped, err := s.drain(ctx, at, manual)
	for i := range slots {
		if slots[i].Job == "hourly" {
			slots[i].BudgetRangeErrors = skipped
		}
	}
	return slots, err
}

func schedule(ctx context.Context, q *dbgen.Queries, slot Slot, dryRun bool) (bool, error) {
	at := pgtype.Timestamptz{Time: slot.Slot, Valid: true}
	if dryRun {
		exists, err := q.HasSlot(ctx, dbgen.HasSlotParams{Job: slot.Job, SlotAt: at})
		return !exists, err
	}
	rows, err := q.ScheduleSlot(ctx, dbgen.ScheduleSlotParams{Job: slot.Job, SlotAt: at})
	return rows == 1, err
}
