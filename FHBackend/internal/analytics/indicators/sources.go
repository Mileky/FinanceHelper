package indicators

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/analytics/actuals"
	"FinanceHelperBackend/internal/analytics/indicators/internal/dbgen"
	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	"FinanceHelperBackend/internal/planning/application/budgets"
	"FinanceHelperBackend/internal/planning/application/funds"
	"FinanceHelperBackend/internal/planning/application/plans"
	budgetdb "FinanceHelperBackend/internal/planning/infrastructure/postgres/budgets"
	fundsdb "FinanceHelperBackend/internal/planning/infrastructure/postgres/funds"
	plandb "FinanceHelperBackend/internal/planning/infrastructure/postgres/plans"
)

type snapshot struct {
	period, today               string
	known, negative             bool
	sequence, observed          int64
	assets, liabilities, liquid money.Money
	scheduled                   calendar
	funds                       funds.State
	plan                        plans.Version
	budget                      *budgets.Version
}

func Get(ctx context.Context, tx pgx.Tx, owner string, month, today time.Time, fact actuals.Report) (Report, error) {
	var id pgtype.UUID
	if !ledger.ValidID(owner) || id.Scan(owner) != nil || month.Day() != 1 || month.Year() < 1 || today.Year() < 1 {
		return Report{}, daily.ErrInvalid
	}
	q := dbgen.New(tx)
	s, err := balances(ctx, q, id)
	if err != nil {
		return Report{}, err
	}
	s.period, s.today = month.Format("2006-01"), today.Format(time.DateOnly)
	s.scheduled, err = readCalendar(ctx, q, id, month, today)
	if err != nil {
		return Report{}, err
	}
	s.funds, err = fundsdb.New(tx).Read(ctx, owner, s.today)
	if err != nil {
		return Report{}, err
	}
	if s.funds.Reserve.Basis == funds.Historical {
		start := time.Date(today.Year(), today.Month(), 1, 0, 0, 0, 0, time.UTC)
		s.observed, err = q.ObservedMonths(ctx, dbgen.ObservedMonthsParams{OwnerID: id, MonthStart: date(start)})
		if err != nil {
			return Report{}, err
		}
	}
	state, err := budgetdb.New(tx).Current(ctx, owner, s.period)
	if err != nil {
		return Report{}, err
	}
	s.budget = state.Approved
	s.plan, err = plandb.New(tx).LatestPlan(ctx, owner)
	if err != nil && !errors.Is(err, daily.ErrNotFound) {
		return Report{}, err
	}
	report, err := calculate(s, fact)
	if err != nil {
		return Report{}, err
	}
	if err := report.forecastGoals(ctx, tx, owner, s.funds, s.plan, true); err != nil {
		return Report{}, err
	}
	return report, nil
}

func Obligations(ctx context.Context, tx pgx.Tx, owner string, month, today time.Time) (debts.MonthlyObligations, error) {
	var id pgtype.UUID
	if !ledger.ValidID(owner) || id.Scan(owner) != nil || month.Day() != 1 || month.Year() < 1 || today.Year() < 1 {
		return debts.MonthlyObligations{}, daily.ErrInvalid
	}
	fact, err := actuals.Get(ctx, tx, owner, month, actuals.Filter{})
	if err != nil {
		return debts.MonthlyObligations{}, err
	}
	c, err := readCalendar(ctx, dbgen.New(tx), id, month, today)
	if err != nil {
		return debts.MonthlyObligations{}, err
	}
	canEstimate := month.Format("2006-01") >= today.Format("2006-01")
	var plan *Movements
	if canEstimate && fact.Income.IsZero() && c.Inflow.IsZero() {
		v, err := plandb.New(tx).LatestPlan(ctx, owner)
		if err != nil && !errors.Is(err, daily.ErrNotFound) {
			return debts.MonthlyObligations{}, err
		}
		for _, m := range v.Result.Months {
			if m.Month == month.Format("2006-01") {
				plan = &Movements{Inflow: m.Income}
				break
			}
		}
	}
	b, err := burden(fact.Income, c, plan, canEstimate)
	if err != nil {
		return debts.MonthlyObligations{}, err
	}
	return debts.MonthlyObligations{
		Due: b.Obligatory, Unpaid: c.DebtPayments, Income: b.Income, IncomeSource: b.IncomeSource,
		BurdenStatus: b.Status, BurdenPercent: b.Percent, UnknownMinimum: c.unknown,
	}, nil
}

func date(t time.Time) pgtype.Date { return pgtype.Date{Time: t, Valid: true} }

func balances(ctx context.Context, q *dbgen.Queries, id pgtype.UUID) (snapshot, error) {
	b, err := q.Balances(ctx, id)
	if err != nil {
		return snapshot{}, err
	}
	s := snapshot{sequence: b.LedgerSequence, known: b.Known > 0, negative: b.Negative}
	s.assets, err = financedb.MoneyFromNumeric(b.Assets)
	if err != nil {
		return snapshot{}, err
	}
	s.liabilities, err = financedb.MoneyFromNumeric(b.Liabilities)
	if err != nil {
		return snapshot{}, err
	}
	s.liquid, err = financedb.MoneyFromNumeric(b.Available)
	return s, err
}

func readCalendar(ctx context.Context, q *dbgen.Queries, id pgtype.UUID, month, today time.Time) (calendar, error) {
	row, err := q.Calendar(ctx, dbgen.CalendarParams{OwnerID: id, MonthStart: date(month), Today: date(today)})
	if err != nil {
		return calendar{}, err
	}
	c := calendar{estimated: row.Estimated, pastIncome: row.PastIncome}
	for _, v := range []struct {
		dst *money.Money
		n   pgtype.Numeric
	}{
		{&c.Inflow, row.Inflow}, {&c.Outflow, row.Outflow},
		{&c.DebtPayments, row.DebtRemaining}, {&c.required, row.Obligatory},
	} {
		*v.dst, err = financedb.MoneyFromNumeric(v.n)
		if err != nil {
			return calendar{}, err
		}
	}
	missing, err := q.Unscheduled(ctx, dbgen.UnscheduledParams{
		OwnerID: id, MonthStart: date(month), UntilDate: date(month.AddDate(0, 1, 0)),
	})
	if err != nil {
		return calendar{}, err
	}
	for _, d := range missing {
		balance, err := financedb.MoneyFromNumeric(d.Balance)
		if err != nil {
			return calendar{}, err
		}
		paid, err := financedb.MoneyFromNumeric(d.Paid)
		if err != nil {
			return calendar{}, err
		}
		if !balance.IsPositive() && !paid.IsPositive() {
			continue
		}
		if !d.Minimum.Valid {
			c.unknown = true
			continue
		}
		minimum, err := financedb.MoneyFromNumeric(d.Minimum)
		if err != nil {
			return calendar{}, err
		}
		if err := c.estimate(minimum, balance, paid); err != nil {
			return calendar{}, err
		}
	}
	c.Net, err = c.Inflow.Sub(c.Outflow)
	return c, err
}
