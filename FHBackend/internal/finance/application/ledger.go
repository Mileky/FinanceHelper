package application

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"regexp"
	"slices"
	"time"

	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
)

type Kind string

const (
	CreateAccount Kind = "create_account"
	Post          Kind = "post"
	Reverse       Kind = "reverse"
	Replace       Kind = "replace"
)

type Metadata struct {
	Key, RequestID, Reason string
}

type Command struct {
	Meta       Metadata
	Kind       Kind
	Account    ledger.Account
	Posting    ledger.Posting
	OriginalID string
}

type Result struct {
	AccountID, TransactionID, ReversalID string
	PostedAt                             time.Time
}

type LedgerPoster interface {
	Apply(context.Context, identity.Principal, Command) (Result, error)
}

type Reader interface {
	Balance(context.Context, identity.Principal, string) (money.Money, error)
	Historical(context.Context, identity.Principal, string, string, *time.Time) (money.Money, error)
}

type UnitOfWork interface {
	WithinIdempotent(context.Context, func(context.Context, LedgerPoster) (Result, error)) (Result, error)
}

type Service struct {
	Reader
	work UnitOfWork
}

func New(work UnitOfWork, reader Reader) *Service {
	return &Service{Reader: reader, work: work}
}

func (s *Service) Execute(ctx context.Context, actor identity.Principal, cmd Command) (Result, error) {
	cmd.Posting.Entries = slices.Clone(cmd.Posting.Entries)
	return s.work.WithinIdempotent(ctx, func(ctx context.Context, poster LedgerPoster) (Result, error) {
		return poster.Apply(ctx, actor, cmd)
	})
}

var keyPattern = regexp.MustCompile(`^[!-~]{1,128}$`)

func (c Command) validate() error {
	if !keyPattern.MatchString(c.Meta.Key) || !ledger.ValidID(c.Meta.RequestID) || !ledger.ValidCode(c.Meta.Reason) {
		return ErrInvalidInput
	}
	emptyAccount := c.Account == (ledger.Account{})
	p := c.Posting
	emptyPosting := p.SourceKind == "" && p.SourceID == "" && p.BusinessDate == "" && p.Entries == nil
	switch c.Kind {
	case CreateAccount:
		if c.OriginalID != "" || !emptyPosting || c.Account.Validate() != nil {
			return ErrInvalidInput
		}
		if (c.Account.Code == "equity:opening" || c.Account.Code == "equity:adjustment") && c.Account.Type != ledger.Equity {
			return ErrInvalidInput
		}
	case Post:
		if !emptyAccount || c.OriginalID != "" || p.Validate() != nil {
			return ErrInvalidInput
		}
	case Reverse:
		if !emptyAccount || !ledger.ValidID(c.OriginalID) || !emptyPosting {
			return ErrInvalidInput
		}
	case Replace:
		if !emptyAccount || !ledger.ValidID(c.OriginalID) || p.Validate() != nil {
			return ErrInvalidInput
		}
	default:
		return ErrInvalidInput
	}
	return nil
}

func (c Command) fingerprint() ([32]byte, error) {
	body, err := json.Marshal(struct {
		Kind               Kind
		Reason, OriginalID string
		Account            ledger.Account
		Posting            ledger.Posting
	}{c.Kind, c.Meta.Reason, c.OriginalID, c.Account, c.Posting})
	if err != nil {
		return [32]byte{}, err
	}
	return sha256.Sum256(body), nil
}
