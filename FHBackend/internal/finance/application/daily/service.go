package daily

import (
	"cmp"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"FinanceHelperBackend/internal/finance/application"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/internal/importauth"
	"FinanceHelperBackend/internal/identity"
	identityapp "FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/platform/validation"
)

var (
	ErrUnauthorized  = application.ErrUnauthorized
	ErrNotFound      = application.ErrNotFound
	ErrInvalid       = application.ErrInvalidInput
	ErrConflict      = application.ErrConflict
	ErrBeforeOpening = errors.New("operation predates opening balance")
	ErrArchived      = errors.New("account or category archived")
	ErrRefundLimit   = errors.New("refund exceeds remaining purchase allocation")
	ErrHasRefunds    = errors.New("resolve active refunds first")
	validKey         = regexp.MustCompile(`^[!-~]{1,128}$`)
)

type Metadata struct{ Key, RequestID string }

type Filter struct {
	Limit           int
	Cursor, Kind    string
	IncludeArchived bool
}

func (f Filter) PageSize() (int, error) {
	if f.Limit == 0 {
		return 50, nil
	}
	if f.Limit < 1 || f.Limit > 100 {
		return 0, validation.Field(ErrInvalid, "limit", validation.OutOfRange)
	}
	return f.Limit, nil
}

type Page[T any] struct {
	Items      []T        `json:"items"`
	Pagination Pagination `json:"pagination"`
}

type Pagination struct {
	NextCursor string `json:"next_cursor"`
	HasMore    bool   `json:"has_more"`
}

func (p Pagination) MarshalJSON() ([]byte, error) {
	var cursor *string
	if p.HasMore {
		cursor = &p.NextCursor
	}
	return json.Marshal(struct {
		NextCursor *string `json:"next_cursor"`
		HasMore    bool    `json:"has_more"`
	}{cursor, p.HasMore})
}

type CommandStore interface {
	Authorize(context.Context, identity.Principal) (timezone string, at time.Time, err error)
	Receipt(ctx context.Context, owner, scope, key string, hash [32]byte) ([]byte, error)
	Complete(ctx context.Context, owner, id, scope string, meta Metadata, hash [32]byte, result []byte) error
	Technical(ctx context.Context, owner, code string) (ledger.Account, error)
}

type Ports struct {
	Commands   CommandStore
	Operations OperationStore
	Accounts   AccountStore
	Categories CategoryStore
	Ledger     application.LedgerPoster
}

type Session struct {
	Ports
	grant                   importauth.Grant
	Owner, CommandID, Today string
	Timezone                string
	At                      time.Time
	Actor                   identity.Principal
	Meta                    Metadata
}

func (u Session) BusinessTimezone() string {
	return cmp.Or(u.Timezone, "UTC")
}

func newSession(ports Ports, actor identity.Principal, zone string, at time.Time) (Session, error) {
	u := Session{Ports: ports, Owner: actor.UserID, Actor: actor, Timezone: zone, At: at}
	day, err := (identityapp.User{Timezone: u.BusinessTimezone()}).LocalDate(at)
	if err != nil || at.IsZero() || !ledger.ValidDate(day) {
		return Session{}, ErrInvalid
	}
	u.Today = day
	return u, nil
}

type Work interface {
	WithinIdempotent(context.Context, func(context.Context, Ports) (struct{}, error)) (struct{}, error)
}

type Service struct {
	work         Work
	ledgerReader application.Reader
}

func New(work Work, reader application.Reader) *Service {
	return &Service{work: work, ledgerReader: reader}
}

func validText(s string, max int) bool {
	return utf8.ValidString(s) && utf8.RuneCountInString(s) <= max && strings.IndexFunc(s, unicode.IsControl) < 0
}

func newID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[:4], b[4:6], b[6:8], b[8:10], b[10:])
}

type useCase[T any] func(context.Context, Session) (T, error)

func Authorize(ctx context.Context, ports Ports, p identity.Principal) (Session, error) {
	if !ledger.ValidID(p.UserID) || !ledger.ValidID(p.SessionID) {
		return Session{}, ErrUnauthorized
	}
	zone, at, err := ports.Commands.Authorize(ctx, p)
	if err != nil {
		return Session{}, err
	}
	return newSession(ports, p, zone, at)
}

func within[T any](ctx context.Context, s *Service, p identity.Principal, fn useCase[T]) (T, error) {
	var result, zero T
	if !ledger.ValidID(p.UserID) || !ledger.ValidID(p.SessionID) {
		return zero, ErrUnauthorized
	}
	_, err := s.work.WithinIdempotent(ctx, func(ctx context.Context, ports Ports) (struct{}, error) {
		u, err := Authorize(ctx, ports, p)
		if err != nil {
			return struct{}{}, err
		}
		result, err = fn(ctx, u)
		return struct{}{}, err
	})
	if err != nil {
		return zero, err
	}
	return result, nil
}

func mutate[T any](ctx context.Context, s *Service, p identity.Principal, meta Metadata, scope string, payload any, fn useCase[T]) (T, error) {
	if meta.Key == "" && (strings.HasPrefix(scope, "category.") || strings.HasPrefix(scope, "rule.") || scope == "account.update" || scope == "account.archive") {
		meta.Key = newID()
	}
	return within(ctx, s, p, func(ctx context.Context, u Session) (T, error) {
		return Execute(ctx, u, meta, scope, payload, fn)
	})
}

func Execute[T any](ctx context.Context, u Session, meta Metadata, scope string, payload any, fn func(context.Context, Session) (T, error)) (T, error) {
	var zero T
	if !validKey.MatchString(meta.Key) || !ledger.ValidID(meta.RequestID) {
		return zero, ErrInvalid
	}
	body, err := json.Marshal(payload)
	if err != nil {
		return zero, err
	}
	hash := sha256.Sum256(body)
	id := newID()
	u.Meta = meta
	u.CommandID = id
	replay, err := u.Commands.Receipt(ctx, u.Owner, scope, meta.Key, hash)
	if err != nil {
		return zero, err
	}
	if replay != nil {
		var out T
		if err := json.Unmarshal(replay, &out); err != nil {
			return zero, fmt.Errorf("read daily receipt: %w", err)
		}
		return out, nil
	}
	out, err := fn(ctx, u)
	if err != nil {
		return zero, err
	}
	raw, err := json.Marshal(out)
	if err != nil {
		return zero, err
	}
	return out, u.Commands.Complete(ctx, u.Owner, id, scope, meta, hash, raw)
}

func (u Session) ledgerMeta(reason string) application.Metadata {
	return application.Metadata{Key: u.CommandID + "." + reason, RequestID: u.Meta.RequestID, Reason: reason}
}

func (u Session) technical(ctx context.Context, code string) (ledger.Account, error) {
	typ := map[string]ledger.AccountType{
		"equity:opening": ledger.Equity, "equity:adjustment": ledger.Equity, "equity:debt-adjustment": ledger.Equity,
		"income:daily": ledger.Income, "expense:daily": ledger.Expense,
		"expense:interest": ledger.Expense, "expense:fees": ledger.Expense, "expense:penalties": ledger.Expense,
	}[code]
	if typ == "" {
		return ledger.Account{}, ErrInvalid
	}
	a, err := u.Commands.Technical(ctx, u.Owner, code)
	if err == nil {
		if a.Type != typ {
			return ledger.Account{}, ErrConflict
		}
		return a, nil
	}
	if !errors.Is(err, ErrNotFound) {
		return ledger.Account{}, err
	}
	a = ledger.Account{ID: newID(), Code: code, Type: typ}
	_, err = u.Ledger.Apply(ctx, u.Actor, application.Command{Meta: u.ledgerMeta("create." + code), Kind: application.CreateAccount, Account: a})
	return a, err
}
