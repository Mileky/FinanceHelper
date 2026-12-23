package indicators

import (
	"math/big"

	"FinanceHelperBackend/internal/analytics/actuals"
	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/application/budgets"
	"FinanceHelperBackend/internal/planning/application/funds"
)

type calendar struct {
	Movements
	required                       money.Money
	estimated, pastIncome, unknown bool
}

func (c *calendar) estimate(minimum, balance, paid money.Money) error {
	due, err := debtcalc.EstimateMinimum(&minimum, balance, paid)
	if err != nil {
		return err
	}
	c.estimated = true
	c.required, err = c.required.Add(due.Required)
	if err != nil {
		return err
	}
	c.DebtPayments, err = c.DebtPayments.Add(due.Remaining)
	if err != nil {
		return err
	}
	c.Outflow, err = c.Outflow.Add(due.Remaining)
	return err
}

func calculate(s snapshot, fact actuals.Report) (Report, error) {
	r := Report{
		Month: s.period, AsOf: s.today, LedgerSequence: s.sequence,
		Position: Position{Scope: "KNOWN_ACCOUNTS_ONLY", Assets: s.assets, Liabilities: s.liabilities},
		Warnings: []string{},
	}
	if s.known {
		net, err := s.assets.Sub(s.liabilities)
		if err != nil {
			return Report{}, err
		}
		r.Position.Net = &net
	} else {
		r.Warnings = append(r.Warnings, "NO_KNOWN_ACCOUNTS")
	}
	credit, err := fact.CreditPurchases.Sub(fact.CreditRefunds)
	if err != nil {
		return Report{}, err
	}
	r.CashFlow = Flow{
		Actual:      Movements{Inflow: fact.CashIn, Outflow: fact.CashOut, DebtPayments: fact.DebtPayments, Net: fact.CashFlow},
		Consumption: fact.Consumption, CreditConsumption: credit, ScheduledRemaining: s.scheduled.Movements,
	}
	if err := r.attachPlan(s.plan); err != nil {
		return Report{}, err
	}
	r.Goals = goals(s.funds.Goals, s.plan)
	r.DebtBurden, err = burden(fact.Income, s.scheduled, r.CashFlow.PlanRemaining, r.Month >= r.AsOf[:7])
	if err != nil {
		return Report{}, err
	}
	r.Coverage, err = coverage(s)
	if err != nil {
		return Report{}, err
	}
	r.Budget, err = budget(s.budget, fact.Consumption)
	if err != nil {
		return Report{}, err
	}
	if s.scheduled.unknown {
		r.Warnings = append(r.Warnings, "UNKNOWN_DEBT_MINIMUM")
	}
	if s.scheduled.estimated {
		r.Warnings = append(r.Warnings, "ESTIMATED_PAYMENTS")
	}
	if s.scheduled.pastIncome {
		r.Warnings = append(r.Warnings, "PAST_INCOME_EXCLUDED")
	}
	if s.negative {
		r.Warnings = append(r.Warnings, "NEGATIVE_ASSET_BALANCE")
	}
	if s.funds.Reserve.Basis == funds.Historical && s.observed < 3 {
		r.Warnings = append(r.Warnings, "LIMITED_HISTORY")
	}
	if !r.Coverage.EssentialMonthly.IsPositive() {
		r.Warnings = append(r.Warnings, "UNKNOWN_ESSENTIAL_SPENDING")
	}
	return r, nil
}

func burden(income money.Money, c calendar, plan *Movements, canEstimate bool) (Burden, error) {
	b := Burden{Obligatory: c.required, Income: income, IncomeSource: "ACTUAL"}
	if c.Inflow.IsPositive() {
		b.IncomeSource = "SCHEDULED"
		if income.IsPositive() {
			b.IncomeSource = "ACTUAL_AND_SCHEDULED"
		}
		var err error
		b.Income, err = income.Add(c.Inflow)
		if err != nil {
			return Burden{}, err
		}
	} else if canEstimate && income.IsZero() && plan != nil && plan.Inflow.IsPositive() {
		b.Income, b.IncomeSource = plan.Inflow, "APPROVED_PLAN"
	}
	switch {
	case !b.Income.IsPositive():
		b.Status = "NO_INCOME"
	case c.unknown:
		b.Status = "UNKNOWN_OBLIGATIONS"
	default:
		b.Status = "OK"
		ratio := big.NewRat(b.Obligatory.Kopecks(), b.Income.Kopecks())
		percent := ratio.Mul(ratio, big.NewRat(100, 1)).FloatString(2)
		b.Percent = &percent
	}
	return b, nil
}

func coverage(s snapshot) (Coverage, error) {
	r := s.funds.Reserve
	c := Coverage{Basis: r.Basis, EssentialMonthly: r.EssentialMonthly, ReserveEnabled: r.Enabled,
		ReserveAmount: r.Allocated, ReserveMonths: r.CoverageMonths}
	free := max(int64(0), s.liquid.Kopecks())
	for _, amount := range s.funds.Reserved {
		free = max(0, free-amount.Kopecks())
	}
	var err error
	c.FreeAmount, err = money.FromKopecks(free)
	if err != nil {
		return Coverage{}, err
	}
	if c.EssentialMonthly.IsPositive() {
		months := big.NewRat(free, c.EssentialMonthly.Kopecks()).FloatString(2)
		c.FreeMonths = &months
	}
	return c, nil
}

func budget(approved *budgets.Version, spent money.Money) (Budget, error) {
	if approved == nil {
		return Budget{Total: budgets.Progress{Actual: spent, Status: "UNSET"}}, nil
	}
	progress, err := budgets.Measure(approved.TotalLimit, spent)
	if err != nil {
		return Budget{}, err
	}
	b := Budget{Total: progress, ApprovedRevision: &approved.Revision}
	if progress.Remaining.Kopecks() < 0 {
		b.Excess = progress.Remaining.Abs()
	}
	return b, nil
}
