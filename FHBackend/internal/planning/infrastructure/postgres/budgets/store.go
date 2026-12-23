package budgetdb

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/application/budgets"
	"FinanceHelperBackend/internal/planning/infrastructure/postgres/budgets/internal/dbgen"
)

type Store struct{ q *dbgen.Queries }

var _ budgets.Store = (*Store)(nil)

func New(tx pgx.Tx) *Store { return &Store{q: dbgen.New(tx)} }

const monthFormat = "2006-01"

func key(owner, month string) (pgtype.UUID, pgtype.Date, error) {
	var id pgtype.UUID
	d, err := time.Parse(monthFormat, month)
	if err != nil || d.Year() < 1 || !ledger.ValidID(owner) || id.Scan(owner) != nil {
		return pgtype.UUID{}, pgtype.Date{}, daily.ErrInvalid
	}
	return id, pgtype.Date{Time: d, Valid: true}, nil
}

func dbError(err error) error {
	if errors.Is(err, pgx.ErrNoRows) {
		return daily.ErrConflict
	}
	if e, ok := errors.AsType[*pgconn.PgError](err); ok {
		switch e.Code {
		case "23505":
			return daily.ErrConflict
		case "23514":
			if e.ConstraintName == "budget_version_sequence" {
				return daily.ErrConflict
			}
			return daily.ErrInvalid
		case "23503":
			return daily.ErrNotFound
		case "22003":
			return money.ErrRange
		}
	}
	return err
}

func (s *Store) LockMonth(ctx context.Context, owner, month string) error {
	id, _, err := key(owner, month)
	if err != nil {
		return err
	}
	return s.q.LockMonth(ctx, dbgen.LockMonthParams{OwnerID: id, MonthKey: owner + ":" + month})
}

func DataPresent(ctx context.Context, pool *pgxpool.Pool, owner string) (bool, error) {
	var id pgtype.UUID
	if !ledger.ValidID(owner) || id.Scan(owner) != nil {
		return false, daily.ErrInvalid
	}
	return dbgen.New(pool).BudgetDataPresent(ctx, id)
}
