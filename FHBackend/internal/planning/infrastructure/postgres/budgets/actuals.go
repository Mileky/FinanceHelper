package budgetdb

import (
	"context"
	"encoding/json"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	"FinanceHelperBackend/internal/planning/application/budgets"
	"FinanceHelperBackend/internal/planning/infrastructure/postgres/budgets/internal/dbgen"
)

func (s *Store) Spend(ctx context.Context, owner, month string) (budgets.Actuals, error) {
	id, date, err := key(owner, month)
	if err != nil {
		return budgets.Actuals{}, err
	}
	rows, err := s.q.Spend(ctx, dbgen.SpendParams{OwnerID: id, YearMonth: date})
	if err != nil {
		return budgets.Actuals{}, err
	}
	return actuals(rows)
}

func actuals(rows []dbgen.SpendRow) (budgets.Actuals, error) {
	a := budgets.Actuals{System: make(map[string]money.Money), User: make(map[string]money.Money)}
	for _, r := range rows {
		amount, err := financedb.MoneyFromNumeric(r.Amount)
		if err != nil {
			return budgets.Actuals{}, fmt.Errorf("read net budget consumption: %w: %w", money.ErrRange, err)
		}
		switch {
		case r.UserCategoryID.Valid:
			a.User[r.UserCategoryID.String()] = amount
		case r.SystemCode != "":
			a.System[r.SystemCode] = amount
		default:
			a.Total = amount
		}
	}
	return a, nil
}

func (s *Store) SyncThresholds(ctx context.Context, ref budgets.MonthRef, revision int64, levels map[string]string, at time.Time) error {
	id, date, err := key(ref.Owner, ref.Month)
	if err != nil || revision < 1 || at.IsZero() {
		return daily.ErrInvalid
	}
	if levels == nil {
		levels = map[string]string{}
	}
	payload, err := json.Marshal(levels)
	if err != nil {
		return fmt.Errorf("encode budget thresholds: %w", err)
	}
	return dbError(s.q.SyncThresholds(ctx, dbgen.SyncThresholdsParams{
		OwnerID: id, YearMonth: date, Revision: revision, Levels: payload,
		CheckedAt: pgtype.Timestamptz{Time: at, Valid: true},
	}))
}
