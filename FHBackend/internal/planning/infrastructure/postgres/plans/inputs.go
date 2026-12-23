package plandb

import (
	"context"
	"time"

	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
	"FinanceHelperBackend/internal/planning/infrastructure/postgres/plans/internal/dbgen"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
	"github.com/jackc/pgx/v5/pgtype"
)

func (s *Store) Cash(ctx context.Context, owner string) ([]plans.Account, int64, error) {
	rows, err := s.q.Cash(ctx, platformdb.EntityID(owner))
	if err != nil {
		return nil, 0, err
	}
	items := make([]plans.Account, len(rows))
	for i, row := range rows {
		amount, err := financedb.MoneyFromNumeric(row.NormalBalance)
		if err != nil {
			return nil, 0, err
		}
		items[i] = plans.Account{ID: row.ID.String(), Balance: amount}
	}
	seq, err := s.q.LedgerSequence(ctx, platformdb.EntityID(owner))
	return items, seq, err
}

func (s *Store) Scheduled(ctx context.Context, owner string, until time.Time) ([]plans.Scheduled, error) {
	rows, err := s.q.Scheduled(ctx, dbgen.ScheduledParams{
		OwnerID: platformdb.EntityID(owner), UntilDate: pgtype.Date{Time: until, Valid: true},
	})
	if err != nil {
		return nil, err
	}
	items := make([]plans.Scheduled, len(rows))
	for i, row := range rows {
		amount, err := financedb.MoneyFromNumeric(row.Remaining)
		if err != nil {
			return nil, err
		}
		kind := plancalc.Discretionary
		switch {
		case row.Kind == "DEBT":
			kind = plancalc.Debt
		case row.Direction == "INCOME":
			kind = plancalc.Income
		case row.Necessity:
			kind = plancalc.Essential
		}
		items[i] = plans.Scheduled{
			Event: plancalc.Event{
				ID: row.ID.String(), Date: row.DueDate.Time.Format(time.DateOnly), Amount: amount,
				Kind: kind, Source: row.Kind + "_" + row.AmountMode, SystemCode: row.SystemCode,
				UserCategoryID: optional(row.UserCategoryID),
			},
			Revision: row.Revision, DebtID: optional(row.DebtID), InstallmentID: optional(row.DebtInstallmentID),
		}
	}
	return items, nil
}

func (s *Store) CashFlows(ctx context.Context, owner, from, to string) ([]plans.Flow, error) {
	date := func(raw string) pgtype.Date {
		d, err := time.Parse(time.DateOnly, raw)
		return pgtype.Date{Time: d, Valid: err == nil}
	}
	rows, err := s.q.CashFlows(ctx, dbgen.CashFlowsParams{OwnerID: platformdb.EntityID(owner), FromDate: date(from), ToDate: date(to)})
	if err != nil {
		return nil, err
	}
	items := make([]plans.Flow, len(rows))
	for i, row := range rows {
		amount, err := financedb.MoneyFromNumeric(row.Amount)
		if err != nil {
			return nil, err
		}
		items[i] = plans.Flow{
			Month: row.YearMonth, Kind: row.Kind, SystemCode: row.SystemCode,
			UserCategoryID: optional(row.UserCategoryID), Necessity: row.Necessity, Amount: amount,
		}
	}
	return items, nil
}

func (s *Store) SavingFlows(ctx context.Context, owner, zone string, since time.Time) ([]plans.Flow, error) {
	rows, err := s.q.SavingFlows(ctx, dbgen.SavingFlowsParams{
		OwnerID: platformdb.EntityID(owner), Zone: zone, SinceTime: timestamp(since),
	})
	if err != nil {
		return nil, err
	}
	items := make([]plans.Flow, len(rows))
	for i, row := range rows {
		amount, err := financedb.MoneyFromNumeric(row.Amount)
		if err != nil {
			return nil, err
		}
		items[i] = plans.Flow{Month: row.YearMonth, GoalID: optional(row.GoalID), Amount: amount}
	}
	return items, nil
}
