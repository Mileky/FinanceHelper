package scheduler

import (
	"context"
	"errors"
	"regexp"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/async/scheduler/internal/dbgen"
	calendarapp "FinanceHelperBackend/internal/calendar/application"
	"FinanceHelperBackend/internal/planning/application/budgets"
	"FinanceHelperBackend/internal/platform/postgres"
)

var errHourly = errors.New("hourly work remains unfinished")
var sqlState = regexp.MustCompile(`^[0-9A-Z]{5}$`)

func (s *Scheduler) drain(ctx context.Context, at time.Time, manual bool) (int, error) {
	start, err := s.jobs.PassStarted(ctx)
	if err != nil {
		return 0, err
	}
	if err := s.jobs.MarkInterruptedHourly(ctx, start); err != nil {
		return 0, err
	}
	var skipped int
	var failures error
	for {
		job, err := s.jobs.ClaimHourly(ctx, dbgen.ClaimHourlyParams{Cutoff: start, Manual: manual})
		if errors.Is(err, pgx.ErrNoRows) {
			return skipped, failures
		}
		if err != nil {
			return skipped, err
		}
		n, err := s.execute(ctx, job, at)
		if err == nil {
			skipped += n
			continue
		}
		if saveErr := s.fail(ctx, job, err); saveErr != nil {
			return skipped, saveErr
		}
		failures = errHourly
	}
}

func (s *Scheduler) execute(ctx context.Context, claim dbgen.ClaimHourlyRow, at time.Time) (int, error) {
	check, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	return s.run.WithinIdempotent(check, func(ctx context.Context, store stores) (int, error) {
		job, err := store.slots.LockHourly(ctx, dbgen.LockHourlyParams(claim))
		if errors.Is(err, pgx.ErrNoRows) {
			return 0, nil
		}
		if err != nil {
			return 0, err
		}
		when := at
		if job.RunAt.Time.After(at) {
			when = job.RunAt.Time
		}
		skipped, err := s.check(ctx, store, job, when)
		if err != nil {
			return 0, err
		}
		return skipped, store.slots.CompleteHourly(ctx, claim.ID)
	})
}

func (s *Scheduler) check(ctx context.Context, store stores, job dbgen.LockHourlyRow, at time.Time) (int, error) {
	owner := job.OwnerID.String()
	switch job.Kind {
	case "BUDGET":
		ref := budgets.MonthRef{Owner: owner, Month: job.YearMonth.Time.Format("2006-01")}
		return budgets.CheckThresholds(ctx, store.budgets, ref, at)
	case "CALENDAR":
		if err := calendarapp.Generate(ctx, store.calendar, owner, at); err != nil {
			return 0, err
		}
		return 0, store.slots.EmitDebtReminders(ctx, dbgen.EmitDebtRemindersParams{
			OwnerID: job.OwnerID, AtTime: pgtype.Timestamptz{Time: at, Valid: true}, LeadDays: s.leadDays,
		})
	default:
		return 0, errors.New("unrecognized hourly job")
	}
}

func (s *Scheduler) fail(ctx context.Context, job dbgen.ClaimHourlyRow, cause error) error {
	cleanup, cancel := context.WithTimeout(context.WithoutCancel(ctx), 2*time.Second)
	defer cancel()
	return s.jobs.FailHourly(cleanup, dbgen.FailHourlyParams{
		ID: job.ID, Attempts: job.Attempts, LastError: pgtype.Text{String: failureCode(cause), Valid: true},
	})
}

func failureCode(err error) string {
	switch {
	case errors.Is(err, postgres.ErrCommitUnknown):
		return "COMMIT_UNKNOWN"
	case postgres.IsTimeout(err):
		return "TIMEOUT"
	case errors.Is(err, context.Canceled):
		return "INTERRUPTED"
	}
	if e, ok := errors.AsType[*pgconn.PgError](err); ok && sqlState.MatchString(e.Code) {
		return "SQLSTATE_" + e.Code
	}
	return "ERROR"
}
