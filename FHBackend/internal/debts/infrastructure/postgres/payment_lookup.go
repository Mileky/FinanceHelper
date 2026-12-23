package debtdb

import (
	"context"
	"encoding/json"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/debts/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/infrastructure/postgres"
)

func (s *Store) FindPayments(ctx context.Context, owner string, f debts.PaymentFilter) (daily.Page[debts.PaymentMatch], error) {
	var out daily.Page[debts.PaymentMatch]
	p, err := newPage(owner, f.Filter)
	if err != nil {
		return out, err
	}
	args := dbgen.FindPaymentsParams{OwnerID: p.owner, CursorID: p.cursor, MaxRows: p.limit + 1}
	if f.PaymentID != "" {
		args.PaymentID, err = requiredID(f.PaymentID)
	} else {
		args.AccountID, err = requiredID(f.AccountID)
		if err != nil {
			return out, err
		}
		args.BusinessDate, err = date(f.BusinessDate)
		args.Amount = postgres.MoneyToNumeric(f.Amount)
	}
	if err != nil {
		return out, err
	}
	rows, err := s.q.FindPayments(ctx, args)
	if err != nil {
		return out, dbError(err)
	}
	out.Items = make([]debts.PaymentMatch, 0, len(rows))
	for i, r := range rows {
		if i == int(p.limit) {
			out.Pagination = daily.Pagination{HasMore: true, NextCursor: out.Items[i-1].ID}
			break
		}
		var fact debts.Fact
		if err := json.Unmarshal(r.Details, &fact); err != nil {
			return daily.Page[debts.PaymentMatch]{}, err
		}
		out.Items = append(out.Items, debts.PaymentMatch{ID: fact.ID, DebtID: r.DebtID.String(), Name: r.Name, Creditor: r.Creditor,
			BusinessDate: fact.BusinessDate, Amount: fact.Amount, Split: fact.Split, Reversed: r.Reversed})
	}
	return out, nil
}
