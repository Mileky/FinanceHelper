package debts

import (
	"context"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

type PlanReader interface {
	LockOwner(ctx context.Context, owner string) error
	Resource(ctx context.Context, actor daily.Session, q PlanQuery) (PlanResource, error)
	PlanBasis(ctx context.Context, actor daily.Session) (string, error)
	OfferRedirect(ctx context.Context, actor daily.Session, debt Debt, amount money.Money) error
}

type PlanQuery struct {
	ID, AsOf string
	Months   int
	DebtIDs  []string
}

type PlanResource struct {
	PlanID           string       `json:"plan_id"`
	Revision         int64        `json:"revision"`
	AsOf             string       `json:"as_of"`
	LedgerSequence   int64        `json:"ledger_sequence"`
	ForecastVersions []string     `json:"forecast_versions"`
	Sources          []PlanSource `json:"sources"`
	Months           []PlanMonth  `json:"months"`
}

type PlanSource struct {
	Kind     string `json:"kind"`
	Key      string `json:"key"`
	Revision int64  `json:"revision"`
}

type PlanMonth struct {
	Month         string            `json:"month"`
	Opening       money.Money       `json:"opening"`
	Income        money.Money       `json:"income"`
	Essential     money.Money       `json:"essential"`
	Discretionary money.Money       `json:"discretionary"`
	Reserve       money.Money       `json:"reserve"`
	Goals         money.Money       `json:"goals"`
	Protected     money.Money       `json:"protected"`
	OtherDebts    money.Money       `json:"other_debts"`
	Minimum       money.Money       `json:"minimum"`
	PlannedExtra  money.Money       `json:"planned_extra"`
	Free          money.Money       `json:"free"`
	Available     money.Money       `json:"available"`
	AmountSources map[string]string `json:"amount_sources"`
	Uncertainty   string            `json:"uncertainty"`
}

func (s *Service) scenarioWork(p identity.Principal, checkPlan bool) transaction {
	if !checkPlan {
		return s.work.WithinIdempotent
	}
	return func(ctx context.Context, fn func(context.Context, Ports) (struct{}, error)) (struct{}, error) {
		return s.work.WithinIdempotent(ctx, func(ctx context.Context, ports Ports) (struct{}, error) {
			if !ledger.ValidID(p.UserID) || !ledger.ValidID(p.SessionID) {
				return struct{}{}, daily.ErrUnauthorized
			}
			if ports.Plans != nil {
				if err := ports.Plans.LockOwner(ctx, p.UserID); err != nil {
					return struct{}{}, err
				}
			}
			return fn(ctx, ports)
		})
	}
}

func (u session) planResource(ctx context.Context, run Scenario, id string) (PlanResource, error) {
	if u.plans == nil {
		return PlanResource{}, daily.ErrConflict
	}
	q := PlanQuery{ID: id, AsOf: run.Assumptions.AsOf, Months: run.Assumptions.Months}
	for _, d := range run.Debts {
		q.DebtIDs = append(q.DebtIDs, d.ID)
	}
	return u.plans.Resource(ctx, u.Session, q)
}

func (u session) bindPlan(ctx context.Context, run *Scenario, id string) error {
	in := &run.Assumptions
	switch {
	case !ledger.ValidID(id):
		return invalid("plan_id", validation.InvalidID)
	case !in.MonthlyBudget.IsZero():
		return invalid("parameters.monthly_budget", validation.Unexpected)
	case in.Budgets != nil:
		return invalid("parameters.budgets", validation.Unexpected)
	case !in.Goals.IsZero():
		return invalid("parameters.goals", validation.Unexpected)
	case !in.Reserve.IsZero():
		return invalid("parameters.reserve", validation.Unexpected)
	case !in.Uncertainty.IsZero():
		return invalid("parameters.uncertainty", validation.Unexpected)
	case in.ForecastVersion != "":
		return invalid("parameters.forecast_version", validation.Unexpected)
	}
	resource, err := u.planResource(ctx, *run, id)
	if err != nil {
		return err
	}
	run.PlanResource = &resource
	for _, month := range resource.Months {
		in.Budgets = append(in.Budgets, month.Available)
	}
	return nil
}
