package application

import (
	"context"

	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/internal/importauth"
	"FinanceHelperBackend/internal/identity"
)

type Journal interface {
	Reserve(context.Context, identity.Principal, Kind, string, [32]byte) (commandID string, replay *Result, err error)
	Create(context.Context, string, ledger.Account) (Result, error)
	Original(context.Context, string, string) (ledger.Posting, error)
	LockAccounts(context.Context, string, []string) (map[string]ledger.Account, error)
	Append(ctx context.Context, owner, originalID string, reversal, posting ledger.Posting) (Result, error)
	Complete(ctx context.Context, owner, commandID string, cmd Command, result Result) error
}

type poster struct {
	journal Journal
	grant   importauth.Grant
}

func NewPoster(j Journal) LedgerPoster {
	return &poster{journal: j}
}

func NewImportPoster(j Journal, grant importauth.Grant) LedgerPoster {
	return &poster{journal: j, grant: grant}
}

func (p *poster) Apply(ctx context.Context, actor identity.Principal, cmd Command) (Result, error) {
	if p.grant.Batch() != "" {
		if !p.grant.Allows(actor) {
			return Result{}, ErrUnauthorized
		}
	} else if !ledger.ValidID(actor.UserID) || !ledger.ValidID(actor.SessionID) {
		return Result{}, ErrUnauthorized
	}
	if err := cmd.validate(); err != nil {
		return Result{}, err
	}
	hash, err := cmd.fingerprint()
	if err != nil {
		return Result{}, err
	}
	id, replay, err := p.journal.Reserve(ctx, actor, cmd.Kind, cmd.Meta.Key, hash)
	if err != nil {
		return Result{}, err
	}
	if replay != nil {
		return *replay, nil
	}

	var result Result
	if cmd.Kind == CreateAccount {
		result, err = p.journal.Create(ctx, actor.UserID, cmd.Account)
	} else {
		result, err = p.post(ctx, actor.UserID, cmd)
	}
	if err != nil {
		return Result{}, err
	}
	if err := p.journal.Complete(ctx, actor.UserID, id, cmd, result); err != nil {
		return Result{}, err
	}
	return result, nil
}

func (p *poster) post(ctx context.Context, owner string, cmd Command) (Result, error) {
	var reversal ledger.Posting
	if cmd.OriginalID != "" {
		original, err := p.journal.Original(ctx, owner, cmd.OriginalID)
		if err != nil {
			return Result{}, err
		}
		if cmd.Kind == Replace && (original.SourceID != cmd.Posting.SourceID || original.SourceKind != cmd.Posting.SourceKind) {
			return Result{}, ErrConflict
		}
		reversal = original.Reverse()
	}

	var ids []string
	seen := make(map[string]bool)
	for _, posting := range []ledger.Posting{reversal, cmd.Posting} {
		for _, e := range posting.Entries {
			if !seen[e.AccountID] {
				seen[e.AccountID] = true
				ids = append(ids, e.AccountID)
			}
		}
	}
	accounts, err := p.journal.LockAccounts(ctx, owner, ids)
	if err != nil {
		return Result{}, err
	}
	if len(accounts) != len(ids) {
		return Result{}, ErrNotFound
	}
	if err := validateOffset(cmd.Posting, accounts); err != nil {
		return Result{}, err
	}
	return p.journal.Append(ctx, owner, cmd.OriginalID, reversal, cmd.Posting)
}

func validateOffset(p ledger.Posting, accounts map[string]ledger.Account) error {
	if p.SourceKind != "opening" && p.SourceKind != "adjustment" {
		for _, line := range p.Entries {
			switch accounts[line.AccountID].Code {
			case "equity:opening", "equity:adjustment":
				return ErrInvalidInput
			}
		}
		return nil
	}
	if len(p.Entries) != 2 {
		return ErrInvalidInput
	}
	a, b := accounts[p.Entries[0].AccountID], accounts[p.Entries[1].AccountID]
	if a.Type == ledger.Equity {
		a, b = b, a
	}
	if (a.Type != ledger.Asset && a.Type != ledger.Liability) || b.Type != ledger.Equity || b.Code != "equity:"+p.SourceKind {
		return ErrInvalidInput
	}
	return nil
}
