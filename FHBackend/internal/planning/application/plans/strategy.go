package plans

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"slices"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
	"FinanceHelperBackend/internal/platform/validation"
)

const (
	asRequested    = "AS_REQUESTED"
	reduceExtra    = "REDUCE_EXTRA"
	reduceSpending = "REDUCE_DISCRETIONARY"
)

func (s *Service) PreviewDebt(ctx context.Context, p identity.Principal, id string, redirect bool, in ApplyInput) (Application, error) {
	if in.Confirm {
		return Application{}, validation.Field(daily.ErrInvalid, "confirm", validation.Unexpected)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (Application, error) {
		return u.debtAction(ctx, id, redirect, in)
	})
}

func (s *Service) ApplyDebt(ctx context.Context, p identity.Principal, m daily.Metadata, id string, redirect bool, in ApplyInput) (Application, error) {
	if !in.Confirm {
		return Application{}, confirmationRequired()
	}
	scope := "strategy.apply"
	if redirect {
		scope = "redirect.apply"
	}
	return mutate(ctx, s, p, m, scope, id, in, func(ctx context.Context, u session) (Application, error) {
		return u.debtAction(ctx, id, redirect, in)
	})
}

type debtRequest struct {
	offer    Redirect
	run      *debts.Scenario
	strategy string
	selected []string
	months   map[string][]plancalc.DebtTarget
	horizon  int
}

func (u session) debtAction(ctx context.Context, id string, redirect bool, in ApplyInput) (Application, error) {
	if !ledger.ValidID(id) {
		return Application{}, daily.ErrNotFound
	}
	if in.Strategy != "" && !slices.Contains([]string{debtcalc.Avalanche, debtcalc.Snowball, debtcalc.Personalized}, in.Strategy) {
		return Application{}, validation.Field(daily.ErrInvalid, "strategy", validation.Invalid)
	}
	if in.Alternative == "" {
		in.Alternative = asRequested
	}
	if !slices.Contains([]string{asRequested, reduceExtra, reduceSpending}, in.Alternative) {
		return Application{}, validation.Field(daily.ErrInvalid, "alternative", validation.Invalid)
	}
	basis, err := u.planBasis(ctx)
	if err != nil {
		return Application{}, err
	}
	a := Application{Strategy: in.Strategy, Basis: basis, Alternative: in.Alternative, Options: []DebtOption{}, Warnings: []string{}}
	var req debtRequest
	if redirect {
		req, err = u.redirectRequest(ctx, id, in, &a)
	} else {
		req, err = u.strategyRequest(ctx, id, in, &a)
	}
	if err != nil {
		return Application{}, err
	}
	if in.Basis != "" && in.Basis != basis {
		return Application{}, daily.ErrConflict
	}
	if req.horizon == 0 {
		return a, unavailable(in.Confirm)
	}
	normalized, err := json.Marshal(struct {
		Scenario, Redirect, Strategy, Target, Alternative, Basis string
		Amount                                                   money.Money
	}{
		a.ScenarioID, a.RedirectID, a.Strategy, a.TargetID, a.Alternative, a.Basis, req.offer.Amount,
	})
	if err != nil {
		return Application{}, err
	}
	key := sha256.Sum256(normalized)
	if in.Confirm {
		prior, err := u.ports.Decisions.Applied(ctx, u.Owner, key)
		if err != nil {
			return Application{}, err
		}
		if prior != nil {
			return *prior, nil
		}
	}
	if redirect && req.offer.Status != "OPEN" {
		return Application{}, daily.ErrConflict
	}
	base, err := u.debtBaseline(ctx, req.horizon)
	if err != nil {
		return Application{}, err
	}
	proposal, err := u.debtOptions(ctx, base, req, &a)
	if err != nil {
		return Application{}, err
	}
	if !in.Confirm {
		return a, nil
	}
	if proposal == nil {
		return Application{}, daily.ErrConflict
	}
	if err := u.persist(ctx, *proposal); err != nil {
		return Application{}, err
	}
	a.Proposal = proposal
	if err := u.ports.Decisions.RecordApplication(ctx, u.Owner, key, a); err != nil {
		return Application{}, err
	}
	if redirect {
		req.offer.Status, req.offer.ProposalID = Proposed, proposal.ID
		if err := u.ports.Decisions.DecideRedirect(ctx, u.Owner, req.offer, u.At); err != nil {
			return Application{}, err
		}
	}
	return a, nil
}

func unavailable(confirm bool) error {
	if confirm {
		return daily.ErrConflict
	}
	return nil
}

func (u session) strategyRequest(ctx context.Context, id string, in ApplyInput, a *Application) (debtRequest, error) {
	if in.TargetID != "" {
		return debtRequest{}, validation.Field(daily.ErrInvalid, "target_id", validation.Unexpected)
	}
	if in.Amount != nil {
		return debtRequest{}, validation.Field(daily.ErrInvalid, "amount", validation.Unexpected)
	}
	run, err := u.ports.Debts.Scenario(ctx, u.Owner, id)
	if err != nil {
		return debtRequest{}, err
	}
	if run.PlanBasis != a.Basis || run.Assumptions.AsOf != u.Today || run.CalculatorVersion != debtcalc.CalculatorVersion {
		return debtRequest{}, daily.ErrConflict
	}
	if res := run.PlanResource; res != nil {
		if _, err := u.debtResourcePlan(ctx, res.PlanID); err != nil {
			return debtRequest{}, err
		}
	}
	a.ScenarioID = id
	if a.Strategy == "" {
		a.Strategy = run.AcceptedStrategy
	}
	if a.Strategy == "" {
		return debtRequest{}, validation.Field(daily.ErrInvalid, "strategy", validation.Required)
	}
	i := slices.IndexFunc(run.Results, func(r debtcalc.ScenarioResult) bool { return r.Strategy == a.Strategy })
	if i < 0 {
		return debtRequest{}, daily.ErrConflict
	}
	result := run.Results[i]
	a.Warnings = append(a.Warnings, result.Warnings...)
	if !result.Feasible {
		a.Warnings = append(a.Warnings, "REDUCE_EXTRA", "REVIEW_PLAN")
		return debtRequest{}, nil
	}
	r := debtRequest{run: &run, strategy: a.Strategy, horizon: min(12, run.Assumptions.Months), months: map[string][]plancalc.DebtTarget{}}
	if run.Assumptions.Months > 12 {
		a.Warnings = append(a.Warnings, "PLAN_HORIZON_LIMIT")
	}
	for _, d := range run.Debts {
		r.selected = append(r.selected, d.ID)
	}
	for i, m := range result.Months[:min(r.horizon, len(result.Months))] {
		r.months[m.Month] = monthTargets(m)
		if run.PlanResource != nil && slices.Contains(result.Warnings, "EXTRA_CAPPED") {
			var want money.Money
			if run.Assumptions.Extra != nil {
				want = *run.Assumptions.Extra
			} else if len(run.Assumptions.Extras) > i {
				want = run.Assumptions.Extras[i]
			}
			if want.Compare(floorSub(m.Available, m.Minimum)) > 0 {
				previous := make([]money.Money, i)
				for j := range i {
					previous[j] = result.Months[j].Extra
				}
				target, ok, err := r.reallocate(previous, want)
				if err != nil {
					return debtRequest{}, err
				}
				if ok {
					r.months[m.Month] = target
				}
			}
		}
	}
	return r, nil
}

func (u session) redirectRequest(ctx context.Context, id string, in ApplyInput, a *Application) (debtRequest, error) {
	offer, err := u.redirect(ctx, id)
	if err != nil {
		return debtRequest{}, err
	}
	if offer.Status != "OPEN" && offer.Status != Proposed {
		return debtRequest{}, daily.ErrConflict
	}
	a.RedirectID = id
	if in.Amount != nil {
		if !in.Amount.IsPositive() {
			return debtRequest{}, validation.Field(daily.ErrInvalid, "amount", validation.Positive)
		}
		offer.Amount = *in.Amount
	}
	if a.Strategy == "" {
		a.Strategy = offer.Strategy
	}
	offer.Strategy = a.Strategy
	if in.TargetID == "" && a.Strategy == "" {
		return debtRequest{}, validation.Field(daily.ErrInvalid, "strategy", validation.Required)
	}
	portfolio, err := u.ports.Debts.List(ctx, u.Owner)
	if err != nil {
		return debtRequest{}, err
	}
	if in.TargetID != "" {
		if !ledger.ValidID(in.TargetID) {
			return debtRequest{}, validation.Field(daily.ErrInvalid, "target_id", validation.InvalidID)
		}
		i := slices.IndexFunc(portfolio, func(d debts.Debt) bool { return d.ID == in.TargetID })
		if i < 0 {
			return debtRequest{}, daily.ErrNotFound
		}
		portfolio = portfolio[i : i+1]
		if offer.Strategy == "" {
			offer.Strategy = debtcalc.Avalanche
		}
	}
	a.TargetID = offer.target(portfolio, u.Today)
	if a.TargetID == "" {
		a.Warnings = append(a.Warnings, "NO_ELIGIBLE_DEBT", "REVIEW_PLAN")
		return debtRequest{}, nil
	}
	horizon := 12
	if u.approved > 0 {
		horizon = 3
	}
	return debtRequest{selected: []string{a.TargetID}, offer: offer, horizon: horizon}, nil
}

func (u session) debtBaseline(ctx context.Context, horizon int) (Version, error) {
	for !supported(horizon) {
		horizon++
	}
	in := PlanInput{Name: "План погашения долгов"}
	if u.approved > 0 {
		v, err := u.ports.Store.LatestPlan(ctx, u.Owner)
		if err != nil {
			return Version{}, err
		}
		in.ParentID = v.ID
		in.Options = v.Parameters.Options
		horizon = max(horizon, in.Options.Horizon)
		snap, err := u.capture(ctx, basis{Horizon: horizon})
		if err != nil {
			return Version{}, err
		}
		in.Options.Overrides = nil
		for _, o := range v.Parameters.Options.Overrides {
			if o.Month >= u.Today[:7] {
				in.Options.Overrides = append(in.Options.Overrides, o)
			}
		}
		for _, m := range v.Result.Months {
			if m.Month < u.Today[:7] {
				continue
			}
			i := slices.IndexFunc(in.Options.Overrides, func(o plancalc.Override) bool { return o.Month == m.Month })
			if v.Parameters.DebtScenarioID == "" && (i < 0 || len(in.Options.Overrides[i].DebtTargets) == 0) {
				continue
			}
			o := monthEdit(&in.Options, m.Month)
			o.DebtTargets = nil
			o.DebtExtra = new(money.Money)
			for _, p := range m.DebtPayments {
				if p.Extra.IsPositive() && slices.ContainsFunc(snap.Debts, func(d Projection) bool { return d.DebtID == p.DebtID && d.Balance.IsPositive() }) {
					o.DebtTargets = append(o.DebtTargets, plancalc.DebtTarget{DebtID: p.DebtID, Amount: p.Extra})
					if err := add(o.DebtExtra, p.Extra); err != nil {
						return Version{}, err
					}
				}
			}
		}
	}
	in.Options.Horizon = horizon
	v, err := u.build(ctx, in, Proposed)
	if errors.Is(err, plancalc.ErrInvalid) {
		return Version{}, daily.ErrConflict
	}
	return v, err
}

func monthEdit(options *plancalc.Options, month string) *plancalc.Override {
	for i, o := range options.Overrides {
		if o.Month == month {
			return &options.Overrides[i]
		}
	}
	options.Overrides = append(options.Overrides, plancalc.Override{Month: month})
	return &options.Overrides[len(options.Overrides)-1]
}

func monthTargets(m debtcalc.ScenarioMonth) []plancalc.DebtTarget {
	var targets []plancalc.DebtTarget
	for _, p := range m.Payments {
		if p.Extra.IsPositive() {
			targets = append(targets, plancalc.DebtTarget{DebtID: p.DebtID, Amount: p.Extra})
		}
	}
	return targets
}

func (r debtRequest) reallocate(previous []money.Money, want money.Money) ([]plancalc.DebtTarget, bool, error) {
	count := len(previous) + 1
	in := debtcalc.ScenarioInput{AsOf: r.run.Assumptions.AsOf, Months: count, Extras: append(previous, want), Budgets: make([]money.Money, count)}
	i := slices.IndexFunc(r.run.Results, func(v debtcalc.ScenarioResult) bool { return v.Strategy == r.strategy })
	for j, extra := range in.Extras {
		budget, err := r.run.Results[i].Months[j].Minimum.Add(extra)
		if err != nil {
			return nil, false, err
		}
		in.Budgets[j] = budget
	}
	results, err := debtcalc.CompareStrategies(in, r.run.Debts)
	if err != nil {
		return nil, false, err
	}
	for _, result := range results {
		if result.Strategy != r.strategy {
			continue
		}
		if !result.Feasible {
			return nil, false, nil
		}
		if len(result.Months) < count {
			return nil, true, nil
		}
		return monthTargets(result.Months[count-1]), true, nil
	}
	return nil, false, daily.ErrConflict
}
