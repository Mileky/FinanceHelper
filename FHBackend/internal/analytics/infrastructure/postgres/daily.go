package analyticsdb

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/analytics/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/platform/postgres"
)

func RegisterDaily(ctx context.Context, tx pgx.Tx, eventID string) error {
	q, id := dbgen.New(tx), postgres.UUID(eventID)
	created, err := q.RegisterDaily(ctx, id)
	if err != nil || created == 0 {
		return err
	}
	return q.EnqueueDailyMonths(ctx, id)
}

func (s *Store) ResumeDaily(ctx context.Context, eventID string) error {
	id := postgres.UUID(eventID)
	attempt, err := s.q.StartDaily(ctx, id)
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	for {
		key, done, err := s.dailyStep(ctx, id)
		if err != nil {
			cleanup, cancel := context.WithTimeout(context.WithoutCancel(ctx), 2*time.Second)
			defer cancel()
			recordErr := s.q.FailDaily(cleanup, dbgen.FailDailyParams{
				EventID: id, Attempts: attempt, OwnerID: key.OwnerID, YearMonth: key.YearMonth,
				Reason: dailyFailure(err),
			})
			return errors.Join(err, recordErr)
		}
		if done {
			return nil
		}
	}
}

func (s *Store) dailyStep(ctx context.Context, id pgtype.UUID) (dbgen.NextDailyMonthRow, bool, error) {
	var key dbgen.NextDailyMonthRow
	var done bool
	err := s.snapshot(ctx, func(ctx context.Context, tx pgx.Tx) error {
		q := dbgen.New(tx)
		var err error
		key, err = q.NextDailyMonth(ctx, id)
		done = errors.Is(err, pgx.ErrNoRows)
		if done {
			return q.FinishDaily(ctx, id)
		}
		if err != nil {
			return err
		}
		if _, _, err = checkMonth(ctx, tx, dbgen.AnalyticsSourceMonth(key), true); err != nil {
			return err
		}
		return q.FinishDailyMonth(ctx, dbgen.FinishDailyMonthParams{
			EventID: id, OwnerID: key.OwnerID, YearMonth: key.YearMonth,
		})
	})
	return key, done, err
}

func dailyFailure(err error) string {
	switch {
	case errors.Is(err, postgres.ErrCommitUnknown):
		return "COMMIT_UNKNOWN"
	case errors.Is(err, context.Canceled):
		return "INTERRUPTED"
	case postgres.IsTimeout(err):
		return "TIMEOUT"
	default:
		return "DATABASE_ERROR"
	}
}
