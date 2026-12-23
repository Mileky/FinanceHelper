package debts

import (
	"context"
	"slices"
	"strings"

	finance "FinanceHelperBackend/internal/finance/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
)

func (u session) metadata(reason string) finance.Metadata {
	return finance.Metadata{Key: u.CommandID + "." + reason, RequestID: u.Meta.RequestID, Reason: reason}
}

func (u session) openLiability(ctx context.Context, d Debt) error {
	account := ledger.Account{ID: d.ID, Code: "liability:" + d.ID, Type: ledger.Liability}
	_, err := u.Ledger.Apply(ctx, u.Actor, finance.Command{Kind: finance.CreateAccount, Meta: u.metadata("debt.create"), Account: account})
	if err != nil || d.OpeningBalance.IsZero() {
		return err
	}
	offset, err := u.DebtOffset(ctx, "equity:opening")
	if err != nil {
		return err
	}
	post, err := ledger.Opening(account, offset, d.OpeningBalance, d.ID, d.OpeningDate)
	if err != nil {
		return daily.ErrInvalid
	}
	_, err = u.Ledger.Apply(ctx, u.Actor, finance.Command{Kind: finance.Post, Meta: u.metadata("debt.opening"), Posting: post})
	return err
}

func (u session) cashLedgerAccount(ctx context.Context, f Fact) (string, error) {
	accounts, err := u.Accounts.LockAccounts(ctx, u.Owner, []string{f.AccountID})
	if err != nil {
		return "", err
	}
	a, ok := accounts[f.AccountID]
	if !ok {
		return "", daily.ErrNotFound
	}
	if a.Archived {
		return "", daily.ErrArchived
	}
	if f.BusinessDate < a.OpeningDate {
		return "", daily.ErrBeforeOpening
	}
	return a.LedgerAccountID, nil
}

func (u session) paymentEntries(ctx context.Context, id string, f Fact) ([]ledger.Entry, error) {
	cash, err := u.cashLedgerAccount(ctx, f)
	if err != nil {
		return nil, err
	}
	entries := []ledger.Entry{{AccountID: cash, Side: ledger.Credit, Amount: f.Amount}}
	if f.Split.Principal.IsPositive() {
		entries = append(entries, ledger.Entry{AccountID: id, Side: ledger.Debit, Amount: f.Split.Principal})
	}
	for _, charge := range []struct {
		code   string
		amount money.Money
	}{
		{"expense:interest", f.Split.Interest}, {"expense:fees", f.Split.Fees}, {"expense:penalties", f.Split.Penalties},
	} {
		if charge.amount.IsZero() {
			continue
		}
		offset, err := u.DebtOffset(ctx, charge.code)
		if err != nil {
			return nil, err
		}
		entries = append(entries, ledger.Entry{AccountID: offset.ID, Side: ledger.Debit, Amount: charge.amount})
	}
	return entries, nil
}

func (u session) post(ctx context.Context, d *Debt, f Fact) error {
	if err := d.checkFact(f, u.debtToday); err != nil {
		return err
	}
	if !f.Amount.IsZero() {
		posting := ledger.Posting{SourceID: f.ID, SourceKind: "debt." + strings.ToLower(f.Kind), BusinessDate: f.BusinessDate}
		if f.Kind == payment {
			entries, err := u.paymentEntries(ctx, d.ID, f)
			if err != nil {
				return err
			}
			posting.Entries = entries
		} else {
			code := "expense:daily"
			if f.Kind == reconciliation {
				code = "equity:debt-adjustment"
			}
			offset, err := u.DebtOffset(ctx, code)
			if err != nil {
				return err
			}
			side := ledger.Credit
			if f.Kind == refund || !f.Amount.IsPositive() {
				side = ledger.Debit
			}
			target := d.ID
			if f.Kind == refund && f.AccountID != "" {
				target, err = u.cashLedgerAccount(ctx, f)
				if err != nil {
					return err
				}
			}
			posting.Entries = []ledger.Entry{
				{AccountID: target, Side: side, Amount: f.Amount.Abs()},
				{AccountID: offset.ID, Side: side.Opposite(), Amount: f.Amount.Abs()},
			}
		}
		res, err := u.Ledger.Apply(ctx, u.Actor, finance.Command{Kind: finance.Post, Meta: u.metadata(posting.SourceKind), Posting: posting})
		if err != nil {
			return err
		}
		f.LedgerTransactionID = res.TransactionID
	}
	d.Facts = append(d.Facts, f)
	return d.checkTimeline()
}

func (d Debt) checkTimeline() error {
	facts := slices.Clone(d.Facts)
	slices.SortStableFunc(facts, func(a, b Fact) int { return strings.Compare(a.BusinessDate, b.BusinessDate) })
	balance := d.OpeningBalance
	for i, f := range facts {
		var err error
		switch f.Kind {
		case purchase, reconciliation:
			balance, err = balance.Add(f.Amount)
		case refund:
			if f.AccountID == "" {
				balance, err = balance.Sub(f.Amount)
			}
		case payment:
			balance, err = balance.Sub(f.Split.Principal)
		}
		if err != nil {
			return err
		}
		if i+1 < len(facts) && facts[i+1].BusinessDate == f.BusinessDate {
			continue
		}
		if balance.Kopecks() < 0 {
			return daily.ErrConflict
		}
	}
	return nil
}
