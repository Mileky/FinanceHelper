package debtdb

import (
	"context"
	"encoding/json"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/debts/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/finance/infrastructure/postgres"
)

func decodeDebt(row dbgen.DebtStateRow) (debts.Debt, error) {
	d := debts.Debt{
		ID: row.ID.String(), Kind: row.Kind, Name: row.Name, Creditor: row.Creditor, Timezone: row.Timezone,
		OpeningDate: row.OpeningDate.Time.Format(time.DateOnly), OpeningSource: row.OpeningSource,
		Closed: row.Closed, Revision: row.Revision,
	}
	var err error
	d.OpeningBalance, err = postgres.MoneyFromNumeric(row.OpeningBalance)
	if err != nil {
		return debts.Debt{}, err
	}
	d.LedgerBalance, err = postgres.MoneyFromNumeric(row.NormalBalance)
	if err != nil {
		return debts.Debt{}, err
	}
	if row.CreditLimit.Valid {
		limit, err := postgres.MoneyFromNumeric(row.CreditLimit)
		if err != nil {
			return debts.Debt{}, err
		}
		d.CreditLimit = &limit
	}
	if err := json.Unmarshal(row.Versions, &d.Versions); err != nil {
		return debts.Debt{}, err
	}
	if err := json.Unmarshal(row.Facts, &d.Facts); err != nil {
		return debts.Debt{}, err
	}
	if len(row.Reversals) != 0 {
		var reversals map[string]*debts.PaymentReversal
		if err := json.Unmarshal(row.Reversals, &reversals); err != nil {
			return debts.Debt{}, err
		}
		applyReversals(&d, reversals)
	}
	return d, nil
}

func applyReversals(d *debts.Debt, reversals map[string]*debts.PaymentReversal) {
	originals := make(map[string]string, len(reversals))
	for id, r := range reversals {
		if r.ReplacementID != "" {
			originals[r.ReplacementID] = id
		}
	}
	active := d.Facts[:0]
	for _, f := range d.Facts {
		f.ReplacesPaymentID = originals[f.ID]
		if f.Reversal = reversals[f.ID]; f.Reversal != nil {
			d.ReversedPayments = append(d.ReversedPayments, f)
			continue
		}
		active = append(active, f)
	}
	d.Facts = active
}

func (s *Store) Read(ctx context.Context, owner, id string, lock bool) (debts.Debt, error) {
	user, item, err := key(owner, id)
	if err != nil {
		return debts.Debt{}, err
	}
	if lock {
		if _, err := s.q.LockDebt(ctx, dbgen.LockDebtParams{OwnerID: user, ID: item}); err != nil {
			return debts.Debt{}, dbError(err)
		}
	}
	rows, err := s.q.DebtDetails(ctx, dbgen.DebtDetailsParams{OwnerID: user, Ids: []pgtype.UUID{item}})
	if err != nil {
		return debts.Debt{}, dbError(err)
	}
	if len(rows) == 0 {
		return debts.Debt{}, daily.ErrNotFound
	}
	return decodeDebt(dbgen.DebtStateRow(rows[0]))
}

func (s *Store) List(ctx context.Context, owner string) ([]debts.Debt, error) {
	user, err := requiredID(owner)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.DebtState(ctx, user)
	if err != nil {
		return nil, dbError(err)
	}
	result := make([]debts.Debt, len(rows))
	for i, r := range rows {
		result[i], err = decodeDebt(r)
		if err != nil {
			return nil, err
		}
	}
	return result, nil
}

func (s *Store) Historical(ctx context.Context, owner, id, asOf string) (money.Money, error) {
	user, item, err := key(owner, id)
	if err != nil {
		return money.Money{}, err
	}
	day, err := date(asOf)
	if err != nil {
		return money.Money{}, err
	}
	balance, err := s.q.Historical(ctx, dbgen.HistoricalParams{OwnerID: user, ID: item, AsOf: day})
	if err != nil {
		return money.Money{}, dbError(err)
	}
	return postgres.MoneyFromNumeric(balance)
}
