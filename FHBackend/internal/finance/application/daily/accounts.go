package daily

import (
	"context"
	"strings"
	"time"

	"FinanceHelperBackend/internal/finance/application"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

type Account struct {
	ID              string      `json:"id"`
	Name            string      `json:"name"`
	Kind            string      `json:"kind"`
	OpeningDate     string      `json:"opening_date"`
	OpeningBalance  money.Money `json:"opening_balance"`
	Balance         money.Money `json:"balance"`
	Reserved        money.Money `json:"reserved"`
	Available       money.Money `json:"available"`
	Negative        bool        `json:"negative"`
	Archived        bool        `json:"archived"`
	Revision        int64       `json:"revision"`
	LedgerAccountID string      `json:"-"`
}

type CreateAccount struct {
	Name           string      `json:"name"`
	Kind           string      `json:"kind"`
	OpeningDate    string      `json:"opening_date"`
	OpeningBalance money.Money `json:"opening_balance"`
}

type UpdateAccount struct {
	Name             *string `json:"name,omitempty"`
	Kind             *string `json:"kind,omitempty"`
	ExpectedRevision int64   `json:"expected_revision"`
}

type ReconcileAccount struct {
	ActualBalance    money.Money `json:"actual_balance"`
	BusinessDate     string      `json:"business_date,omitempty"`
	Reason           string      `json:"reason,omitempty"`
	ExpectedRevision int64       `json:"expected_revision"`
}

type Reconciliation struct {
	Account     Account     `json:"account"`
	Delta       money.Money `json:"delta"`
	OperationID string      `json:"operation_id,omitempty"`
}

type AccountStore interface {
	GetAccount(ctx context.Context, owner, id string) (Account, error)
	ListAccounts(ctx context.Context, owner string, filter Filter) (Page[Account], error)
	ListAccountMovements(ctx context.Context, owner string, account Account, filter Filter) (Page[AccountMovement], error)
	LockAccounts(ctx context.Context, owner string, ids []string) (map[string]Account, error)
	InsertAccount(ctx context.Context, owner string, account Account) error
	EditAccount(ctx context.Context, owner, id, name, kind string) error
	ArchiveLinks(ctx context.Context, owner, id string, at time.Time) ([]AccountLink, error)
	ArchiveAccount(ctx context.Context, owner, id string) error
	CurrentOpening(ctx context.Context, owner, ledgerAccountID string) (transactionID, sourceID string, err error)
	MoveOpening(ctx context.Context, owner, batchID, commandID string, prior Account, proposed RebaseInput, originalID string) error
}

func validAccountKind(kind string) bool {
	return kind == "CASH" || kind == "DEBIT" || kind == "SAVINGS"
}

func validAccountName(name string) bool {
	return strings.TrimSpace(name) != "" && validText(name, 100)
}

func (s *Service) Accounts(ctx context.Context, actor identity.Principal, f Filter) (Page[Account], error) {
	if _, err := f.PageSize(); err != nil {
		return Page[Account]{}, err
	}
	if f.Cursor != "" && !ledger.ValidID(f.Cursor) {
		return Page[Account]{}, validation.Field(ErrInvalid, "cursor", validation.Invalid)
	}
	if f.Kind != "" && !validAccountKind(f.Kind) {
		return Page[Account]{}, validation.Field(ErrInvalid, "kind", validation.Invalid)
	}
	return within(ctx, s, actor, func(ctx context.Context, u Session) (Page[Account], error) {
		return u.Accounts.ListAccounts(ctx, u.Owner, f)
	})
}

func (s *Service) Account(ctx context.Context, actor identity.Principal, id string) (Account, error) {
	if !ledger.ValidID(id) {
		return Account{}, validation.Field(ErrInvalid, "id", validation.InvalidID)
	}
	return within(ctx, s, actor, func(ctx context.Context, u Session) (Account, error) {
		return u.Accounts.GetAccount(ctx, u.Owner, id)
	})
}

func (s *Service) HistoricalBalance(ctx context.Context, actor identity.Principal, id, asOf string, knownAt *time.Time) (money.Money, error) {
	a, err := s.Account(ctx, actor, id)
	if err != nil {
		return money.Money{}, err
	}
	return s.ledgerReader.Historical(ctx, actor, a.LedgerAccountID, asOf, knownAt)
}

func (a Account) asset() ledger.Account {
	return ledger.Account{ID: a.LedgerAccountID, Code: "asset:" + a.ID, Type: ledger.Asset}
}

func (s *Service) CreateAccount(ctx context.Context, actor identity.Principal, meta Metadata, in CreateAccount) (Account, error) {
	switch {
	case !validAccountName(in.Name):
		return Account{}, validation.Field(ErrInvalid, "name", validation.Invalid)
	case !validAccountKind(in.Kind):
		return Account{}, validation.Field(ErrInvalid, "kind", validation.Invalid)
	case !ledger.ValidDate(in.OpeningDate):
		return Account{}, validation.Field(ErrInvalid, "opening_date", validation.InvalidDate)
	}
	return mutate(ctx, s, actor, meta, "account.create", in, func(ctx context.Context, u Session) (Account, error) {
		if in.OpeningDate > u.Today {
			return Account{}, validation.Field(ErrInvalid, "opening_date", validation.OutOfRange)
		}
		a := Account{
			ID: newID(), Name: strings.TrimSpace(in.Name), Kind: in.Kind,
			OpeningDate: in.OpeningDate, OpeningBalance: in.OpeningBalance, LedgerAccountID: newID(),
		}
		if _, err := u.Ledger.Apply(ctx, actor, application.Command{
			Kind: application.CreateAccount, Meta: u.ledgerMeta("create.asset"), Account: a.asset(),
		}); err != nil {
			return Account{}, err
		}
		if err := u.Accounts.InsertAccount(ctx, u.Owner, a); err != nil {
			return Account{}, err
		}
		if !in.OpeningBalance.IsZero() {
			offset, err := u.technical(ctx, "equity:opening")
			if err != nil {
				return Account{}, err
			}
			posting, err := ledger.Opening(a.asset(), offset, a.OpeningBalance, a.ID, a.OpeningDate)
			if err != nil {
				return Account{}, err
			}
			if _, err := u.Ledger.Apply(ctx, actor, application.Command{
				Kind: application.Post, Meta: u.ledgerMeta("opening"), Posting: posting,
			}); err != nil {
				return Account{}, err
			}
		}
		return u.Accounts.GetAccount(ctx, u.Owner, a.ID)
	})
}

func (u Session) lockActiveAccount(ctx context.Context, id string, revision int64) (Account, error) {
	accounts, err := u.Accounts.LockAccounts(ctx, u.Owner, []string{id})
	if err != nil {
		return Account{}, err
	}
	a, ok := accounts[id]
	if !ok {
		return Account{}, ErrNotFound
	}
	if a.Archived {
		return Account{}, ErrArchived
	}
	if a.Revision != revision {
		return Account{}, ErrConflict
	}
	return a, nil
}

func (s *Service) UpdateAccount(ctx context.Context, actor identity.Principal, meta Metadata, id string, in UpdateAccount) (Account, error) {
	if err := validateRevision(id, in.ExpectedRevision); err != nil {
		return Account{}, err
	}
	if in.Name == nil && in.Kind == nil {
		return Account{}, validation.Field(ErrInvalid, "body", validation.Required)
	}
	if in.Name != nil && !validAccountName(*in.Name) {
		return Account{}, validation.Field(ErrInvalid, "name", validation.Invalid)
	}
	if in.Kind != nil && !validAccountKind(*in.Kind) {
		return Account{}, validation.Field(ErrInvalid, "kind", validation.Invalid)
	}
	payload := struct {
		ID string
		UpdateAccount
	}{id, in}
	return mutate(ctx, s, actor, meta, "account.update", payload, func(ctx context.Context, u Session) (Account, error) {
		a, err := u.lockActiveAccount(ctx, id, in.ExpectedRevision)
		if err != nil {
			return Account{}, err
		}
		if in.Name != nil {
			a.Name = strings.TrimSpace(*in.Name)
		}
		if in.Kind != nil {
			a.Kind = *in.Kind
		}
		if err := u.Accounts.EditAccount(ctx, u.Owner, id, a.Name, a.Kind); err != nil {
			return Account{}, err
		}
		return u.Accounts.GetAccount(ctx, u.Owner, id)
	})
}

func (s *Service) ArchiveAccount(ctx context.Context, actor identity.Principal, meta Metadata, id string, in ArchiveAccount) (Account, error) {
	if err := validateRevision(id, in.ExpectedRevision); err != nil {
		return Account{}, err
	}
	if !in.valid() {
		return Account{}, validation.Field(ErrInvalid, "links_version", validation.Invalid)
	}
	payload := struct {
		ID           string
		Revision     int64
		ConfirmLinks bool   `json:",omitempty"`
		LinksVersion string `json:",omitempty"`
	}{id, in.ExpectedRevision, in.ConfirmLinks, in.LinksVersion}
	return mutate(ctx, s, actor, meta, "account.archive", payload, func(ctx context.Context, u Session) (Account, error) {
		a, err := u.lockActiveAccount(ctx, id, in.ExpectedRevision)
		if err != nil {
			return Account{}, err
		}
		links, err := u.Accounts.ArchiveLinks(ctx, u.Owner, id, u.At)
		if err != nil {
			return Account{}, err
		}
		if err := in.check(a, links); err != nil {
			return Account{}, err
		}
		if err := u.Accounts.ArchiveAccount(ctx, u.Owner, id); err != nil {
			return Account{}, err
		}
		return u.Accounts.GetAccount(ctx, u.Owner, id)
	})
}

func (s *Service) ReconcileAccount(ctx context.Context, actor identity.Principal, meta Metadata, id string, in ReconcileAccount) (Reconciliation, error) {
	if err := validateRevision(id, in.ExpectedRevision); err != nil {
		return Reconciliation{}, err
	}
	if !validText(in.Reason, 500) {
		return Reconciliation{}, validation.Field(ErrInvalid, "reason", validation.Invalid)
	}
	if in.BusinessDate != "" && !ledger.ValidDate(in.BusinessDate) {
		return Reconciliation{}, validation.Field(ErrInvalid, "business_date", validation.InvalidDate)
	}
	payload := struct {
		ID string
		ReconcileAccount
	}{id, in}
	return mutate(ctx, s, actor, meta, "account.reconcile", payload, func(ctx context.Context, u Session) (Reconciliation, error) {
		date := u.Today
		if in.BusinessDate != "" && in.BusinessDate != date {
			return Reconciliation{}, validation.Field(ErrInvalid, "business_date", validation.OutOfRange)
		}
		a, err := u.lockActiveAccount(ctx, id, in.ExpectedRevision)
		if err != nil {
			return Reconciliation{}, err
		}
		if date < a.OpeningDate {
			return Reconciliation{}, ErrBeforeOpening
		}
		delta, err := in.ActualBalance.Sub(a.Balance)
		if err != nil {
			return Reconciliation{}, validation.Field(ErrInvalid, "actual_balance", validation.OutOfRange)
		}
		if delta.IsZero() {
			return Reconciliation{Account: a}, nil
		}
		offset, err := u.technical(ctx, "equity:adjustment")
		if err != nil {
			return Reconciliation{}, err
		}
		opID := newID()
		posting, err := ledger.Adjustment(a.asset(), offset, delta, opID, date)
		if err != nil {
			return Reconciliation{}, err
		}
		receipt, err := u.Ledger.Apply(ctx, actor, application.Command{
			Kind: application.Post, Meta: u.ledgerMeta("adjustment"), Posting: posting,
		})
		if err != nil {
			return Reconciliation{}, err
		}
		if err := u.saveAdjustment(ctx, opID, a, delta, date, in.Reason, receipt); err != nil {
			return Reconciliation{}, err
		}
		updated, err := u.Accounts.GetAccount(ctx, u.Owner, id)
		if err != nil {
			return Reconciliation{}, err
		}
		if updated.Balance != in.ActualBalance {
			return Reconciliation{}, ErrConflict
		}
		return Reconciliation{Account: updated, Delta: delta, OperationID: opID}, nil
	})
}
