package debts

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	identityapp "FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/platform/validation"
)

const (
	verified       = "VERIFIED_CREDITOR"
	estimated      = "ESTIMATED"
	manual         = "MANUAL"
	calculated     = "CALCULATED"
	payment        = "PAYMENT"
	purchase       = "PURCHASE"
	refund         = "REFUND"
	reconciliation = "RECONCILIATION"
	statement      = "STATEMENT"
)

type Store interface {
	FindPayments(ctx context.Context, owner string, f PaymentFilter) (daily.Page[PaymentMatch], error)
	Create(ctx context.Context, owner string, d Debt) error
	Read(ctx context.Context, owner, id string, lock bool) (Debt, error)
	Historical(ctx context.Context, owner, id, date string) (money.Money, error)
	List(ctx context.Context, owner string) ([]Debt, error)
	DebtPage(ctx context.Context, owner string, f daily.Filter) (daily.Page[Debt], error)
	Save(ctx context.Context, owner string, d Debt) error
	ScenarioPage(ctx context.Context, owner string, f daily.Filter) (daily.Page[Scenario], error)
	Scenario(ctx context.Context, owner, id string) (Scenario, error)
	SaveScenario(ctx context.Context, owner string, v Scenario) error
}
type Ports struct {
	Plans       PlanReader
	Obligations func(ctx context.Context, owner string, month, today time.Time) (MonthlyObligations, error)
	Debts       Store
	Finance     daily.Ports
}
type Work interface {
	WithinSnapshot(context.Context, func(context.Context, Ports) (struct{}, error)) (struct{}, error)
	WithinIdempotent(context.Context, func(context.Context, Ports) (struct{}, error)) (struct{}, error)
}
type Service struct{ work Work }

func New(work Work) *Service { return &Service{work: work} }

type session struct {
	daily.Session
	store     Store
	plans     PlanReader
	debtToday string
}
type action[T any] func(context.Context, session) (T, error)

func within[T any](ctx context.Context, s *Service, p identity.Principal, fn action[T]) (T, error) {
	return inTransaction(ctx, s.work.WithinIdempotent, p, fn)
}

type transaction func(context.Context, func(context.Context, Ports) (struct{}, error)) (struct{}, error)

func inTransaction[T any](ctx context.Context, run transaction, p identity.Principal, fn action[T]) (T, error) {
	var zero, result T
	_, err := run(ctx, func(ctx context.Context, ports Ports) (struct{}, error) {
		actor, err := daily.Authorize(ctx, ports.Finance, p)
		if err != nil {
			return struct{}{}, err
		}
		result, err = fn(ctx, session{Session: actor, store: ports.Debts, plans: ports.Plans})
		return struct{}{}, err
	})
	if err != nil {
		return zero, commandError(err)
	}
	return result, nil
}

func commandError(err error) error {
	if errors.Is(err, debtcalc.ErrInvalid) || errors.Is(err, money.ErrRounding) {
		return errors.Join(daily.ErrInvalid, err)
	}
	return err
}

func invalid(field string, reason validation.Reason) error {
	return validation.Field(daily.ErrInvalid, field, reason)
}

func mutate[T any](ctx context.Context, s *Service, p identity.Principal, m daily.Metadata, scope, id string, in any, fn action[T]) (T, error) {
	return mutateIn(ctx, s.work.WithinIdempotent, p, m, scope, id, in, fn)
}

func mutateIn[T any](ctx context.Context, run transaction, p identity.Principal, m daily.Metadata, scope, id string, in any, fn action[T]) (T, error) {
	return inTransaction(ctx, run, p, func(ctx context.Context, u session) (T, error) {
		payload := struct {
			ID    string
			Input any
		}{id, in}
		return daily.Execute(ctx, u.Session, m, "debt."+scope, payload, func(ctx context.Context, command daily.Session) (T, error) {
			u.Session = command
			return fn(ctx, u)
		})
	})
}

func (u session) read(ctx context.Context, id string, lock bool) (Debt, error) {
	if !ledger.ValidID(id) {
		return Debt{}, invalid("id", validation.InvalidID)
	}
	d, err := u.store.Read(ctx, u.Owner, id, lock)
	if err != nil {
		return Debt{}, err
	}
	if len(d.Versions) == 0 {
		return Debt{}, daily.ErrConflict
	}
	return d, nil
}

type edit func(ctx context.Context, u session, d *Debt) error

func (s *Service) change(ctx context.Context, p identity.Principal, m daily.Metadata, scope, id string, in any, rev int64, fn edit) (View, error) {
	if !ledger.ValidID(id) {
		return View{}, invalid("id", validation.InvalidID)
	}
	if rev <= 0 {
		return View{}, invalid("expected_revision", validation.Positive)
	}
	return mutate(ctx, s, p, m, scope, id, in, func(ctx context.Context, u session) (View, error) {
		return u.change(ctx, id, rev, fn)
	})
}

func (u session) change(ctx context.Context, id string, rev int64, fn edit) (View, error) {
	d, err := u.read(ctx, id, true)
	if err != nil {
		return View{}, err
	}
	if d.Revision != rev || d.Closed {
		return View{}, daily.ErrConflict
	}
	u.debtToday, err = localDate(d.Timezone, u.At)
	if err != nil {
		return View{}, err
	}
	d.Revision++
	if err := fn(ctx, u, &d); err != nil {
		return View{}, err
	}
	if err := u.store.Save(ctx, u.Owner, d); err != nil {
		return View{}, err
	}
	return u.view(ctx, id)
}
func (d Debt) latest() Version { return d.Versions[len(d.Versions)-1] }
func (u session) view(ctx context.Context, id string) (View, error) {
	d, err := u.read(ctx, id, false)
	if err != nil {
		return View{}, err
	}
	return describe(d, u.At)
}

func localDate(zone string, at time.Time) (string, error) {
	day, err := (identityapp.User{Timezone: zone}).LocalDate(at)
	if err != nil {
		return "", daily.ErrInvalid
	}
	return day, nil
}

func validText(s string, n int) bool {
	return strings.TrimSpace(s) != "" && utf8.ValidString(s) && utf8.RuneCountInString(s) <= n && strings.IndexFunc(s, unicode.IsControl) < 0
}

func newID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	b[6] = b[6]&15 | 64
	b[8] = b[8]&63 | 128
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[:4], b[4:6], b[6:8], b[8:10], b[10:])
}

func addTo(dst *money.Money, amount money.Money) error {
	total, err := dst.Add(amount)
	if err == nil {
		*dst = total
	}
	return err
}

func (b Breakdown) Valid(amount money.Money) bool {
	return b.validate(amount) == nil
}

func (b Breakdown) validate(amount money.Money) error {
	if !amount.IsPositive() {
		return invalid("amount", validation.Positive)
	}
	left := amount.Kopecks()
	for _, part := range []struct {
		field string
		value money.Money
	}{
		{"split.principal", b.Principal}, {"split.interest", b.Interest},
		{"split.fees", b.Fees}, {"split.penalties", b.Penalties},
	} {
		if part.value.Kopecks() < 0 {
			return invalid(part.field, validation.NonNegative)
		}
		if part.value.Kopecks() > left {
			return invalid("split", validation.Mismatch)
		}
		left -= part.value.Kopecks()
	}
	if left != 0 {
		return invalid("split", validation.Mismatch)
	}
	return nil
}

func (d Debt) checkDate(date, today string) error {
	if !ledger.ValidDate(date) || date > today {
		return invalidBusinessDate(date)
	}
	if date < d.OpeningDate {
		return daily.ErrBeforeOpening
	}
	return nil
}

func invalidBusinessDate(date string) error {
	if !ledger.ValidDate(date) {
		return invalid("business_date", validation.InvalidDate)
	}
	return invalid("business_date", validation.OutOfRange)
}

func (d Debt) checkFact(f Fact, today string) error {
	if err := d.checkDate(f.BusinessDate, today); err != nil {
		return err
	}
	if f.Reference != "" && !validText(f.Reference, 200) {
		return invalid("reference", validation.Invalid)
	}
	if f.ExternalID != "" && !validText(f.ExternalID, 128) {
		return invalid("external_id", validation.Invalid)
	}
	for _, old := range d.Facts {
		if old.Kind == reconciliation && old.BusinessDate > f.BusinessDate {
			return daily.ErrConflict
		}
		if f.ExternalID != "" && f.ExternalID == old.ExternalID {
			return daily.ErrConflict
		}
	}
	return nil
}
