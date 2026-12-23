package actuals

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/analytics/actuals/internal/dbgen"
	"FinanceHelperBackend/internal/finance/domain/money"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
)

func startOfMonth(month time.Time) time.Time {
	return time.Date(month.Year(), month.Month(), 1, 0, 0, 0, 0, time.UTC)
}

func period(owner string, from, to time.Time) (dbgen.LedgerTotalsParams, error) {
	first, last := startOfMonth(from), startOfMonth(to)
	if last.Before(first) || !last.Before(first.AddDate(1, 0, 0)) {
		return dbgen.LedgerTotalsParams{}, errors.New("expected a range of 1 to 12 months")
	}
	params := dbgen.LedgerTotalsParams{
		MonthStart: pgtype.Date{Time: first, Valid: true},
		MonthEnd:   pgtype.Date{Time: last.AddDate(0, 1, 0), Valid: true},
	}
	err := params.OwnerID.Scan(owner)
	return params, err
}

func Get(ctx context.Context, tx pgx.Tx, owner string, month time.Time, filter Filter) (Report, error) {
	reports, err := Range(ctx, tx, owner, month, month, filter)
	return reports[month.Format("2006-01")], err
}

func Range(ctx context.Context, tx pgx.Tx, owner string, from, to time.Time, filter Filter) (map[string]Report, error) {
	p, err := period(owner, from, to)
	if err != nil {
		return nil, err
	}
	query := dbgen.MonthlyParams{OwnerID: p.OwnerID, MonthStart: p.MonthStart, MonthEnd: p.MonthEnd,
		SystemCode: pgtype.Text{String: filter.SystemCode, Valid: filter.SystemCode != ""}}
	if filter.Necessary != nil {
		query.Necessity = pgtype.Bool{Bool: *filter.Necessary, Valid: true}
	}
	if filter.AccountID != "" {
		if err := query.AccountID.Scan(filter.AccountID); err != nil {
			return nil, err
		}
	}
	if filter.UserCategoryID != "" {
		if err := query.UserCategoryID.Scan(filter.UserCategoryID); err != nil {
			return nil, err
		}
	}
	rows, err := dbgen.New(tx).Monthly(ctx, query)
	if err != nil {
		return nil, err
	}
	reports := make(map[string]Report)
	for date := p.MonthStart.Time; date.Before(p.MonthEnd.Time); date = date.AddDate(0, 1, 0) {
		reports[date.Format("2006-01")] = Report{Categories: []Category{}}
	}
	for len(rows) > 0 {
		n := 1
		for n < len(rows) && rows[n].YearMonth == rows[0].YearMonth {
			n++
		}
		report, err := fromRows(rows[:n])
		if err != nil {
			return nil, err
		}
		reports[rows[0].YearMonth.Time.Format("2006-01")] = report
		rows = rows[n:]
	}
	return reports, nil
}

type column struct {
	dest   *money.Money
	amount pgtype.Numeric
}

func decode(fields ...column) error {
	for _, f := range fields {
		amount, err := financedb.MoneyFromNumeric(f.amount)
		if err != nil {
			return errors.Join(money.ErrRange, err)
		}
		*f.dest = amount
	}
	return nil
}

func fromRows(rows []dbgen.MonthlyRow) (Report, error) {
	if len(rows) == 0 || rows[0].GroupLevel != 1 {
		return Report{}, errors.New("missing monthly total")
	}
	r := Report{Categories: make([]Category, 0, len(rows)-1)}
	t := rows[0]
	if err := decode(
		column{&r.Income, t.Income}, column{&r.Expenses, t.Expenses}, column{&r.Refunds, t.Refunds}, column{&r.Necessary, t.Necessary},
		column{&r.CreditPurchases, t.CreditPurchases}, column{&r.CreditRefunds, t.CreditRefunds},
		column{&r.TransferIn, t.TransferIn}, column{&r.TransferOut, t.TransferOut},
		column{&r.Principal, t.Principal}, column{&r.Interest, t.Interest}, column{&r.Fees, t.Fees}, column{&r.Penalties, t.Penalties},
	); err != nil {
		return Report{}, err
	}
	if err := r.calculate(); err != nil {
		return Report{}, err
	}
	for _, row := range rows[1:] {
		c := Category{SystemCode: row.SystemCode, Label: row.Label}
		if row.UserCategoryID.Valid {
			c.UserCategoryID = row.UserCategoryID.String()
		}
		var expenses, refunds money.Money
		if err := decode(column{&expenses, row.Expenses}, column{&refunds, row.Refunds}, column{&c.Necessary, row.Necessary}); err != nil {
			return Report{}, err
		}
		var err error
		if c.Amount, err = expenses.Sub(refunds); err != nil {
			return Report{}, err
		}
		if c.Optional, err = c.Amount.Sub(c.Necessary); err != nil {
			return Report{}, err
		}
		c.SharePercent = share(c.Amount, r.Consumption)
		r.Categories = append(r.Categories, c)
	}
	return r, nil
}

func Check(ctx context.Context, tx pgx.Tx, owner string, month time.Time, report Report) (bool, error) {
	p, err := period(owner, month, month)
	if err != nil {
		return false, err
	}
	t, err := dbgen.New(tx).LedgerTotals(ctx, p)
	if err != nil || !t.Consistent {
		return false, err
	}
	return matches(report, t)
}

func matches(r Report, t dbgen.LedgerTotalsRow) (bool, error) {
	for _, pair := range []column{
		{&r.Income, t.Income}, {&r.Expenses, t.Expenses}, {&r.Refunds, t.Refunds},
		{&r.CashIn, t.CashIn}, {&r.CashOut, t.CashOut}, {&r.TransferIn, t.TransferIn}, {&r.TransferOut, t.TransferOut},
		{&r.CreditPurchases, t.CreditPurchases}, {&r.CreditRefunds, t.CreditRefunds},
		{&r.DebtPayments, t.DebtPayments}, {&r.Principal, t.Principal}, {&r.Interest, t.Interest}, {&r.Fees, t.Fees}, {&r.Penalties, t.Penalties},
	} {
		got, err := financedb.MoneyFromNumeric(pair.amount)
		if err != nil || got != *pair.dest {
			return false, err
		}
	}
	return r.Income.Kopecks()-r.Consumption.Kopecks() == r.Net.Kopecks() &&
		r.Expenses.Kopecks()-r.Refunds.Kopecks() == r.Consumption.Kopecks() &&
		r.Necessary.Kopecks()+r.Optional.Kopecks() == r.Consumption.Kopecks() &&
		r.CashIn.Kopecks()-r.CashOut.Kopecks() == r.CashFlow.Kopecks(), nil
}
