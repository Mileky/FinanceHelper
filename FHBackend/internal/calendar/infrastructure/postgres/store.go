package calendardb

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/calendar/application"
	"FinanceHelperBackend/internal/calendar/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

type Store struct{ q *dbgen.Queries }

var _ application.Store = (*Store)(nil)

func New(tx pgx.Tx) *Store { return &Store{q: dbgen.New(tx)} }

func date(s string) pgtype.Date {
	t, err := time.Parse(time.DateOnly, s)
	return pgtype.Date{Time: t, Valid: err == nil}
}

func format(d pgtype.Date) string {
	if !d.Valid {
		return ""
	}
	return d.Time.Format(time.DateOnly)
}

func timestamp(at time.Time) pgtype.Timestamptz { return pgtype.Timestamptz{Time: at, Valid: true} }
func text(s string) pgtype.Text                 { return pgtype.Text{String: s, Valid: s != ""} }

func dbError(err error) error {
	if errors.Is(err, pgx.ErrNoRows) {
		return daily.ErrNotFound
	}
	if e, ok := errors.AsType[*pgconn.PgError](err); ok {
		switch e.Code {
		case "23505":
			return daily.ErrConflict
		case "23503":
			return daily.ErrNotFound
		case "23514":
			if e.ConstraintName == "calendar_match_amount" {
				return daily.ErrConflict
			}
			return daily.ErrInvalid
		case "22023", "23502":
			return daily.ErrInvalid
		}
	}
	return err
}

func changed(rows int64, err error) error {
	if err != nil {
		return dbError(err)
	}
	if rows != 1 {
		return daily.ErrConflict
	}
	return nil
}

func DataPresent(ctx context.Context, pool *pgxpool.Pool, owner string) (bool, error) {
	if !ledger.ValidID(owner) {
		return false, daily.ErrInvalid
	}
	return dbgen.New(pool).CalendarDataPresent(ctx, platformdb.EntityID(owner))
}
