package daily

import (
	"context"

	"FinanceHelperBackend/internal/finance/application"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
)

type RebaseInput struct {
	AccountID        string      `json:"account_id"`
	ExpectedRevision int64       `json:"expected_revision"`
	NewDate          string      `json:"new_date"`
	NewOpening       money.Money `json:"new_opening"`
}

func (u Session) Rebase(ctx context.Context, m Metadata, in RebaseInput) (Account, error) {
	if !ledger.ValidID(in.AccountID) || in.ExpectedRevision < 1 || !ledger.ValidDate(in.NewDate) {
		return Account{}, ErrInvalid
	}
	return ExecuteImport(ctx, u, m, "rebase", in, func(ctx context.Context, command Session) (Account, error) {
		a, err := command.lockActiveAccount(ctx, in.AccountID, in.ExpectedRevision)
		if err != nil {
			return Account{}, err
		}
		if in.NewDate > command.Today || in.NewDate >= a.OpeningDate {
			return Account{}, ErrInvalid
		}
		original, source, err := command.Accounts.CurrentOpening(ctx, command.Owner, a.LedgerAccountID)
		if err != nil {
			return Account{}, err
		}
		if a.OpeningBalance.IsZero() != (original == "") {
			return Account{}, ErrConflict
		}
		if err := command.Accounts.MoveOpening(ctx, command.Owner, command.grant.Batch(), command.CommandID, a, in, original); err != nil {
			return Account{}, err
		}
		if err := command.repostOpening(ctx, a, in, original, source); err != nil {
			return Account{}, err
		}
		return command.Accounts.GetAccount(ctx, command.Owner, a.ID)
	})
}

func (u Session) repostOpening(ctx context.Context, a Account, in RebaseInput, original, source string) error {
	cmd := application.Command{Meta: u.ledgerMeta("rebase.opening"), Kind: application.Reverse, OriginalID: original}
	if !in.NewOpening.IsZero() {
		offset, err := u.technical(ctx, "equity:opening")
		if err != nil {
			return err
		}
		cmd.Kind = application.Replace
		if original == "" {
			cmd.Kind = application.Post
			source = u.CommandID
		}
		cmd.Posting, err = ledger.Opening(a.asset(), offset, in.NewOpening, source, in.NewDate)
		if err != nil {
			return ErrInvalid
		}
	} else if original == "" {
		return nil
	}
	_, err := u.Ledger.Apply(ctx, u.Actor, cmd)
	return err
}
