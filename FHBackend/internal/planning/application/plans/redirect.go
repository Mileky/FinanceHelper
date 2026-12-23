package plans

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"slices"
	"time"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
	"FinanceHelperBackend/internal/platform/validation"
)

type DebtDecisions interface {
	ExpireRedirects(ctx context.Context, owner string, at time.Time) error
	Offer(ctx context.Context, owner string, r Redirect) error
	Redirects(ctx context.Context, owner, id string, f daily.Filter) ([]Redirect, error)
	DecideRedirect(ctx context.Context, owner string, r Redirect, at time.Time) error
	CancelProposal(ctx context.Context, owner, id string, at time.Time) error
	Applied(ctx context.Context, owner string, key [32]byte) (*Application, error)
	RecordApplication(ctx context.Context, owner string, key [32]byte, a Application) error
}

type Redirect struct {
	ID         string      `json:"id"`
	DebtID     string      `json:"debt_id"`
	Name       string      `json:"name"`
	FirstMonth string      `json:"first_month"`
	Amount     money.Money `json:"amount"`
	Status     string      `json:"status"`
	Strategy   string      `json:"strategy,omitempty"`
	TargetID   string      `json:"target_id,omitempty"`
	ProposalID string      `json:"proposal_id,omitempty"`
	CreatedAt  time.Time   `json:"created_at"`
}

func (r DebtResources) PlanBasis(ctx context.Context, actor daily.Session) (string, error) {
	u, err := planningSession(ctx, actor, r.Ports)
	if err != nil {
		return "", err
	}
	return u.planBasis(ctx)
}

func (u session) planBasis(ctx context.Context) (string, error) {
	snap, err := u.capture(ctx, basis{Horizon: 12})
	if err != nil {
		return "", err
	}
	data, err := json.Marshal(struct {
		Revision int64
		Version  string
		Snapshot *Snapshot
	}{u.approved, plancalc.CalculatorVersion, snap})
	if err != nil {
		return "", err
	}
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:]), nil
}

func (r DebtResources) OfferRedirect(ctx context.Context, actor daily.Session, d debts.Debt, amount money.Money) error {
	rows, err := r.Ports.Debts.List(ctx, actor.Owner)
	if err != nil {
		return err
	}
	if !slices.ContainsFunc(rows, func(other debts.Debt) bool {
		return !other.Closed && other.ID != d.ID && other.LedgerBalance.IsPositive()
	}) {
		return r.Ports.Decisions.ExpireRedirects(ctx, actor.Owner, actor.At)
	}
	if !amount.IsPositive() {
		return nil
	}
	month, err := time.Parse(monthFormat, actor.Today[:7])
	if err != nil {
		return err
	}
	offer := Redirect{ID: actor.CommandID, DebtID: d.ID, Name: d.Name, Amount: amount, FirstMonth: month.AddDate(0, 1, 0).Format(monthFormat), CreatedAt: actor.At}
	return r.Ports.Decisions.Offer(ctx, actor.Owner, offer)
}

func (u session) redirect(ctx context.Context, id string) (Redirect, error) {
	if !ledger.ValidID(id) {
		return Redirect{}, validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	}
	rows, err := u.ports.Decisions.Redirects(ctx, u.Owner, id, daily.Filter{Limit: 1})
	if err != nil {
		return Redirect{}, err
	}
	if len(rows) == 0 {
		return Redirect{}, daily.ErrNotFound
	}
	if err := u.targets(ctx, rows); err != nil {
		return Redirect{}, err
	}
	return rows[0], nil
}

func (s *Service) Redirect(ctx context.Context, p identity.Principal, id string) (Redirect, error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (Redirect, error) { return u.redirect(ctx, id) })
}
func (s *Service) Redirects(ctx context.Context, p identity.Principal, f daily.Filter) (daily.Page[Redirect], error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (daily.Page[Redirect], error) {
		rows, err := u.ports.Decisions.Redirects(ctx, u.Owner, "", f)
		if err != nil {
			return daily.Page[Redirect]{}, err
		}
		if err := u.targets(ctx, rows); err != nil {
			return daily.Page[Redirect]{}, err
		}
		return page(rows, f, func(v Redirect) string { return v.ID })
	})
}

func (u session) targets(ctx context.Context, rows []Redirect) error {
	if !slices.ContainsFunc(rows, func(v Redirect) bool { return v.Status == "OPEN" && v.Strategy != "" }) {
		return nil
	}
	portfolio, err := u.ports.Debts.List(ctx, u.Owner)
	if err != nil {
		return err
	}
	for i, r := range rows {
		if r.Status == "OPEN" && r.Strategy != "" {
			rows[i].TargetID = r.target(portfolio, u.Today)
		}
	}
	return nil
}

func (r Redirect) target(portfolio []debts.Debt, today string) string {
	first, _ := time.Parse(monthFormat, max(today[:7], r.FirstMonth))
	end := first.AddDate(0, 1, -1).Format(time.DateOnly)
	var candidates []debtcalc.DebtSnapshot
	for _, d := range portfolio {
		if d.Closed || d.ID == r.DebtID || !d.LedgerBalance.IsPositive() {
			continue
		}
		candidates = append(candidates, d.RedirectSnapshot(end))
	}
	return debtcalc.RedirectTarget(candidates, r.Strategy, end, r.Amount)
}

func (s *Service) DismissRedirect(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in ConfirmAction) (Redirect, error) {
	if !in.Confirm {
		return Redirect{}, confirmationRequired()
	}
	return mutate(ctx, s, p, m, "redirect.dismiss", id, in, func(ctx context.Context, u session) (Redirect, error) {
		row, err := u.redirect(ctx, id)
		if err != nil {
			return Redirect{}, err
		}
		if row.Status == "DISMISSED" {
			return row, nil
		}
		if row.Status != "OPEN" {
			return Redirect{}, daily.ErrConflict
		}
		row.Status = "DISMISSED"
		return row, u.ports.Decisions.DecideRedirect(ctx, u.Owner, row, u.At)
	})
}

func (s *Service) CancelProposal(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in DecisionInput) (Version, error) {
	if err := in.validate(); err != nil {
		return Version{}, err
	}
	return mutate(ctx, s, p, m, "cancel", id, in, func(ctx context.Context, u session) (Version, error) {
		v, err := u.load(ctx, id, "id")
		if err != nil {
			return Version{}, err
		}
		if v.Status != Proposed || v.Revision != in.ExpectedRevision || v.Revision <= u.approved {
			return Version{}, daily.ErrConflict
		}
		if err := u.ports.Decisions.CancelProposal(ctx, u.Owner, id, u.At); err != nil {
			return Version{}, err
		}
		v.Status, v.Stale = Cancelled, true
		return v, nil
	})
}
