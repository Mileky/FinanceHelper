package budgetdb

import (
	"context"
	"encoding/json"
	"fmt"
	"math"

	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/finance/application/daily"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	"FinanceHelperBackend/internal/planning/application/budgets"
	"FinanceHelperBackend/internal/planning/infrastructure/postgres/budgets/internal/dbgen"
)

func version(row dbgen.BudgetVersionDetail) (budgets.Version, error) {
	total, err := financedb.MoneyFromNumeric(row.TotalLimit)
	if err != nil {
		return budgets.Version{}, fmt.Errorf("read budget limit: %w", err)
	}
	v := budgets.Version{
		Month: row.YearMonth.Time.Format(monthFormat), Revision: row.Revision, Status: row.Status,
		TotalLimit: total, CreatedAt: row.CreatedAt.Time.UTC(),
	}
	if err = json.Unmarshal(row.Limits, &v.Limits); err != nil {
		return budgets.Version{}, fmt.Errorf("read category limits: %w", err)
	}
	return v, nil
}

func current(rows []dbgen.BudgetVersionDetail) (budgets.State, error) {
	var state budgets.State
	for _, row := range rows {
		v, err := version(row)
		if err != nil {
			return budgets.State{}, err
		}
		if state.Latest == nil || state.Latest.Revision < v.Revision {
			state.Latest = &v
		}
		if v.Status == budgets.Approved {
			state.Approved = &v
		}
	}
	return state, nil
}

func (s *Store) Current(ctx context.Context, owner, month string) (budgets.State, error) {
	id, date, err := key(owner, month)
	if err != nil {
		return budgets.State{}, err
	}
	rows, err := s.q.Current(ctx, dbgen.CurrentParams{OwnerID: id, YearMonth: date})
	if err != nil {
		return budgets.State{}, err
	}
	return current(rows)
}

func (s *Store) History(ctx context.Context, owner, month string, before int64, limit int) ([]budgets.Version, error) {
	id, date, err := key(owner, month)
	if err != nil || before < 0 || limit < 1 || limit > math.MaxInt32 {
		return nil, daily.ErrInvalid
	}
	rows, err := s.q.History(ctx, dbgen.HistoryParams{
		OwnerID: id, YearMonth: date, BeforeRevision: before, MaxRows: int32(limit),
	})
	if err != nil {
		return nil, err
	}
	result := make([]budgets.Version, len(rows))
	for i, row := range rows {
		result[i], err = version(row)
		if err != nil {
			return nil, err
		}
	}
	return result, nil
}

func (s *Store) Append(ctx context.Context, owner string, v budgets.Version) error {
	id, date, err := key(owner, v.Month)
	if err != nil || v.Revision < 1 || v.CreatedAt.IsZero() || v.TotalLimit.Kopecks() < 0 ||
		(v.Status != budgets.Draft && v.Status != budgets.Approved) {
		return daily.ErrInvalid
	}
	if v.Limits == nil {
		v.Limits = []budgets.Limit{}
	}
	limits, err := json.Marshal(v.Limits)
	if err != nil {
		return fmt.Errorf("encode category limits: %w", err)
	}
	if v.Revision == 1 {
		if v.Status != budgets.Draft {
			return daily.ErrConflict
		}
		if err := s.q.CreateMonth(ctx, dbgen.CreateMonthParams{OwnerID: id, YearMonth: date}); err != nil {
			return dbError(err)
		}
	}
	budgetID, err := s.q.AppendVersion(ctx, dbgen.AppendVersionParams{
		OwnerID: id, YearMonth: date, Revision: v.Revision, Status: v.Status,
		TotalLimit: financedb.MoneyToNumeric(v.TotalLimit), Limits: limits,
		CreatedAt: pgtype.Timestamptz{Time: v.CreatedAt, Valid: true},
	})
	if err != nil {
		return dbError(err)
	}
	if v.Status == budgets.Approved || len(v.Limits) == 0 {
		return nil
	}
	return dbError(s.q.SaveLimits(ctx, dbgen.SaveLimitsParams{
		OwnerID: id, BudgetID: budgetID, Revision: v.Revision, Limits: limits,
	}))
}
