package indicators

import (
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/application/funds"
	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

func planned(m plancalc.MonthPlan) (*Movements, error) {
	p := Movements{Inflow: m.Income}
	var err error
	p.DebtPayments, err = m.DebtMinimum.Add(m.DebtExtra)
	if err != nil {
		return nil, err
	}
	p.Outflow, err = money.FromKopecks(m.Essential.Kopecks() + m.Discretionary.Kopecks() + p.DebtPayments.Kopecks())
	if err != nil {
		return nil, err
	}
	p.Net, err = p.Inflow.Sub(p.Outflow)
	return &p, err
}

func (r *Report) attachPlan(v plans.Version) error {
	risk := &r.DeficitRisk
	risk.Months = []RiskMonth{}
	risk.ForecastVersions = append([]string{}, v.Snapshot.ForecastVersions...)
	if v.ID == "" {
		risk.Status = "NO_APPROVED_PLAN"
		return nil
	}
	risk.Status = "EXPIRED"
	risk.PlanID, risk.Revision, risk.AsOf = v.ID, v.Revision, v.Snapshot.Input.AsOf
	risk.CalculatorVersion, risk.LedgerSequence = v.CalculatorVersion, &v.Snapshot.LedgerSequence
	if risk.AsOf != r.AsOf || v.Snapshot.LedgerSequence != r.LedgerSequence {
		r.Warnings = append(r.Warnings, "PLAN_SNAPSHOT_CHANGED")
	}
	for _, m := range v.Result.Months {
		if m.Month == r.Month {
			flow, err := planned(m)
			if err != nil {
				return err
			}
			r.CashFlow.PlanRemaining = flow
		}
		if m.Month < r.AsOf[:7] {
			continue
		}
		risk.Months = append(risk.Months, RiskMonth{Month: m.Month, Closing: m.Closing, Deficit: m.Deficit, TimingGap: m.TimingGap,
			ForecastSource: m.ForecastSource, Uncertainty: m.Uncertainty, Warnings: append([]string{}, m.Warnings...)})
		switch {
		case m.Deficit.IsPositive():
			risk.Status = "DEFICIT"
		case m.TimingGap.IsPositive() && risk.Status != "DEFICIT":
			risk.Status = "TIMING_GAP"
		case risk.Status == "EXPIRED":
			risk.Status = "NO_GAP_IN_PLAN"
		}
	}
	return nil
}

func goals(current []funds.Goal, v plans.Version) []Goal {
	projections := make(map[string]*plancalc.GoalProjection, len(v.Result.Goals))
	for i := range v.Result.Goals {
		p := &v.Result.Goals[i]
		projections[p.GoalID] = p
	}
	result := make([]Goal, 0, len(current))
	for _, g := range current {
		if g.Status == funds.Archived {
			continue
		}
		result = append(result, Goal{ID: g.ID, Name: g.Name, Revision: g.Revision, Status: g.Status, Priority: g.Priority,
			TargetDate: g.TargetDate, TargetAmount: g.TargetAmount, Allocated: g.Allocated, Missing: g.Missing,
			ProgressPercent: g.ProgressPercent, MonthlyRequired: g.MonthlyRequired, Overdue: g.Overdue, PlanProjection: projections[g.ID]})
	}
	return result
}
