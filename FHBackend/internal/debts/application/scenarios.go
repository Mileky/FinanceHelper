package debts

import (
	"context"
	"reflect"
	"slices"
	"time"

	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func (u session) simulate(ctx context.Context, in ScenarioInput) (Scenario, error) {
	switch {
	case len(in.DebtIDs) == 0 || len(in.DebtIDs) > 20:
		return Scenario{}, invalid("debt_ids", validation.OutOfRange)
	case !ledger.ValidDate(in.Parameters.AsOf):
		return Scenario{}, invalid("parameters.as_of", validation.InvalidDate)
	case in.Name != "" && !validText(in.Name, 120):
		return Scenario{}, invalid("name", validation.Invalid)
	case in.Parameters.Months < 1 || in.Parameters.Months > debtcalc.MaxPeriods:
		return Scenario{}, invalid("parameters.months", validation.OutOfRange)
	case in.Parameters.ForecastVersion != "" && !validText(in.Parameters.ForecastVersion, 128):
		return Scenario{}, invalid("parameters.forecast_version", validation.Invalid)
	}
	start, _ := time.Parse("2006-01", in.Parameters.AsOf[:7])
	end := start.AddDate(0, in.Parameters.Months, -1)
	if end.Year() > 9999 {
		return Scenario{}, invalid("parameters.months", validation.OutOfRange)
	}
	if in.ParentID != "" {
		if !ledger.ValidID(in.ParentID) {
			return Scenario{}, invalid("parent_id", validation.InvalidID)
		}
		if _, err := u.store.Scenario(ctx, u.Owner, in.ParentID); err != nil {
			return Scenario{}, err
		}
	}
	ids := slices.Clone(in.DebtIDs)
	slices.Sort(ids)
	run := Scenario{CalculatorVersion: debtcalc.CalculatorVersion, Name: in.Name, Assumptions: in.Parameters, CreatedAt: u.At, ParentID: in.ParentID}
	for i, id := range ids {
		if i > 0 && ids[i-1] == id {
			next := slices.Index(in.DebtIDs, id) + 1
			pos := next + slices.Index(in.DebtIDs[next:], id)
			return Scenario{}, invalid(validation.Index("debt_ids", pos), validation.Duplicate)
		}
		if !ledger.ValidID(id) {
			return Scenario{}, invalid(validation.Index("debt_ids", slices.Index(in.DebtIDs, id)), validation.InvalidID)
		}
		d, err := u.read(ctx, id, true)
		if err != nil {
			return Scenario{}, err
		}
		if d.Closed || !d.LedgerBalance.IsPositive() {
			return Scenario{}, daily.ErrConflict
		}
		if in.Parameters.AsOf < d.OpeningDate {
			return Scenario{}, daily.ErrBeforeOpening
		}
		for _, f := range d.Facts {
			if f.BusinessDate > in.Parameters.AsOf {
				return Scenario{}, daily.ErrConflict
			}
		}
		snap, err := d.scenarioSnapshot(in.Parameters.AsOf, end.Format(time.DateOnly))
		if err != nil {
			return Scenario{}, err
		}
		run.Debts = append(run.Debts, snap)
	}
	if in.PlanID != "" {
		if err := u.bindPlan(ctx, &run, in.PlanID); err != nil {
			return Scenario{}, err
		}
	}
	results, err := debtcalc.CompareStrategies(run.Assumptions, run.Debts)
	if err != nil {
		return Scenario{}, validation.Prefix(err, "parameters")
	}
	run.Results = results
	return run, nil
}

func (d Debt) scenarioSnapshot(asOf, through string) (debtcalc.DebtSnapshot, error) {
	for len(d.Versions) > 0 && d.latest().EffectiveFrom > through {
		d.Versions = d.Versions[:len(d.Versions)-1]
	}
	if len(d.Versions) == 0 {
		return debtcalc.DebtSnapshot{}, daily.ErrConflict
	}
	v, err := d.progress(d.latest(), asOf)
	if err != nil {
		return debtcalc.DebtSnapshot{}, err
	}
	terms, err := d.scenarioTerms(asOf)
	if err != nil {
		return debtcalc.DebtSnapshot{}, err
	}
	snap := debtcalc.DebtSnapshot{ID: d.ID, Kind: d.Kind, Revision: d.Revision, Terms: terms,
		Balance: d.LedgerBalance, Installments: []debtcalc.Installment{}}
	if d.Kind != "CARD" || terms.AnnualRate != nil || len(terms.RateChanges) > 0 {
		carry, err := d.openInterest(asOf, d.LedgerBalance, v.Items)
		if err != nil {
			return debtcalc.DebtSnapshot{}, err
		}
		snap.OpenInterest = &carry
	}
	var lastDue string
	for _, it := range v.Items {
		lastDue = max(lastDue, it.DueDate)
		if it.Remaining.IsPositive() {
			row := installment(it, d.remainingSplit(it))
			row.Contractual = it.Source == verified || it.Source == manual || it.Source == statement
			snap.Installments = append(snap.Installments, row)
		}
	}
	if d.Kind == "CARD" {
		card, remaining, status := d.statementProgress(asOf)
		if status == "PENDING" || status == "EXPIRED" {
			snap.GraceUntil, snap.GraceAmount = card.GraceUntil, &remaining
		}
		if card != nil && card.MinimumPayment != nil {
			lastDue = max(lastDue, card.DueDate)
		}
	}
	if lastDue >= asOf[:7]+"-01" && (len(snap.Installments) == 0 || snap.Installments[len(snap.Installments)-1].DueDate < lastDue) {
		snap.Installments = append(snap.Installments, debtcalc.Installment{DueDate: lastDue})
	}
	if len(snap.Installments) == 0 {
		due, err := d.UnscheduledMinimum(asOf[:7], asOf, d.LedgerBalance, terms.MinimumPayment)
		if err != nil {
			return debtcalc.DebtSnapshot{}, err
		}
		if due.Known {
			snap.FirstMinimum = &due.Remaining
		}
	}
	return snap, nil
}

func (d Debt) scenarioTerms(asOf string) (debtcalc.Terms, error) {
	i := len(d.Versions) - 1
	for i >= 0 && d.Versions[i].EffectiveFrom > asOf {
		i--
	}
	if i < 0 {
		return debtcalc.Terms{}, daily.ErrConflict
	}
	t := d.Versions[i].Terms
	for _, v := range d.Versions[i+1:] {
		next := v.Terms
		if reflect.DeepEqual(t, next) {
			continue
		}
		if next.Method != t.Method || next.DayCount != t.DayCount || next.Rounding != t.Rounding || next.Timing != t.Timing ||
			next.AllowShorten != t.AllowShorten || next.AllowLower != t.AllowLower || !reflect.DeepEqual(next.MinimumPayment, t.MinimumPayment) {
			return debtcalc.Terms{}, daily.ErrConflict
		}
		rate := next.AnnualRate
		future := next.RateChanges
		for len(future) > 0 && future[0].EffectiveFrom <= v.EffectiveFrom {
			rate = &future[0].AnnualRate
			future = future[1:]
		}
		if rate == nil {
			return debtcalc.Terms{}, daily.ErrConflict
		}
		changes := slices.Clone(t.RateChanges)
		for len(changes) > 0 && changes[len(changes)-1].EffectiveFrom >= v.EffectiveFrom {
			changes = changes[:len(changes)-1]
		}
		changes = append(changes, debtcalc.RateChange{EffectiveFrom: v.EffectiveFrom, AnnualRate: *rate})
		t.RateChanges = append(changes, future...)
	}
	return t, nil
}

func (s *Service) Simulate(ctx context.Context, p identity.Principal, in ScenarioInput) (Scenario, error) {
	return inTransaction(ctx, s.scenarioWork(p, in.PlanID != ""), p, func(ctx context.Context, u session) (Scenario, error) { return u.simulate(ctx, in) })
}

func (s *Service) SaveScenario(ctx context.Context, p identity.Principal, m daily.Metadata, in ScenarioInput) (Scenario, error) {
	if !validText(in.Name, 120) {
		return Scenario{}, invalid("name", validation.Invalid)
	}
	return mutateIn(ctx, s.scenarioWork(p, true), p, m, "scenario.save", "", in, func(ctx context.Context, u session) (Scenario, error) {
		run, err := u.simulate(ctx, in)
		if err != nil {
			return Scenario{}, err
		}
		run.ID = u.CommandID
		if u.plans != nil && run.Assumptions.AsOf == u.Today {
			run.PlanBasis, err = u.plans.PlanBasis(ctx, u.Session)
			if err != nil {
				return Scenario{}, err
			}
		}
		return run, u.store.SaveScenario(ctx, u.Owner, run)
	})
}

func (s *Service) Compare(ctx context.Context, p identity.Principal, left, right string) (Comparison, error) {
	if !ledger.ValidID(left) {
		return Comparison{}, invalid("left", validation.InvalidID)
	}
	if !ledger.ValidID(right) {
		return Comparison{}, invalid("right", validation.InvalidID)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (Comparison, error) {
		a, err := u.store.Scenario(ctx, u.Owner, left)
		if err != nil {
			return Comparison{}, err
		}
		b, err := u.store.Scenario(ctx, u.Owner, right)
		if err != nil {
			return Comparison{}, err
		}
		return Comparison{Left: a, Right: b, SameBasis: sameBasis(a, b)}, nil
	})
}

func sameBasis(a, b Scenario) bool {
	x, y := a.Assumptions, b.Assumptions
	if a.CalculatorVersion != b.CalculatorVersion || x.AsOf != y.AsOf || x.Months != y.Months ||
		x.ForecastVersion != y.ForecastVersion || x.Reserve != y.Reserve || x.Goals != y.Goals ||
		x.Uncertainty != y.Uncertainty || !reflect.DeepEqual(a.Debts, b.Debts) || !reflect.DeepEqual(a.PlanResource, b.PlanResource) {
		return false
	}
	if len(x.Budgets) == 0 && len(y.Budgets) == 0 {
		return x.MonthlyBudget == y.MonthlyBudget
	}
	if len(x.Budgets) > 0 && len(y.Budgets) > 0 {
		return slices.Equal(x.Budgets, y.Budgets)
	}
	if len(x.Budgets) == 0 {
		x, y = y, x
	}
	for _, budget := range x.Budgets {
		if budget != y.MonthlyBudget {
			return false
		}
	}
	return true
}

func (s *Service) AcceptScenario(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in AcceptInput) (Scenario, error) {
	switch {
	case !in.Confirm:
		return Scenario{}, invalid("confirm", validation.Invalid)
	case !ledger.ValidID(id):
		return Scenario{}, invalid("id", validation.InvalidID)
	case !slices.Contains([]string{debtcalc.Avalanche, debtcalc.Snowball, debtcalc.Personalized}, in.Strategy):
		return Scenario{}, invalid("strategy", validation.Invalid)
	}
	return mutateIn(ctx, s.scenarioWork(p, true), p, m, "scenario.accept", id, in, func(ctx context.Context, u session) (Scenario, error) {
		run, err := u.store.Scenario(ctx, u.Owner, id)
		if err != nil {
			return Scenario{}, err
		}
		if run.AcceptedStrategy != "" || run.CalculatorVersion != debtcalc.CalculatorVersion ||
			!slices.ContainsFunc(run.Results, func(r debtcalc.ScenarioResult) bool { return r.Strategy == in.Strategy && r.Feasible }) {
			return Scenario{}, daily.ErrConflict
		}
		for _, snapshot := range run.Debts {
			current, err := u.read(ctx, snapshot.ID, true)
			if err != nil {
				return Scenario{}, err
			}
			if current.Closed || current.Revision != snapshot.Revision || current.LedgerBalance != snapshot.Balance {
				return Scenario{}, daily.ErrConflict
			}
		}
		if run.PlanResource != nil {
			current, err := u.planResource(ctx, run, run.PlanResource.PlanID)
			if err != nil {
				return Scenario{}, err
			}
			if !reflect.DeepEqual(current, *run.PlanResource) {
				return Scenario{}, daily.ErrConflict
			}
		}
		run.ParentID, run.ID, run.AcceptedStrategy, run.CreatedAt = id, u.CommandID, in.Strategy, u.At
		return run, u.store.SaveScenario(ctx, u.Owner, run)
	})
}
