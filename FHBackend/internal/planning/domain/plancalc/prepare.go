package plancalc

import (
	"cmp"
	"slices"
	"strconv"
	"strings"
	"time"

	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/platform/validation"
)

const (
	reserve   = "RESERVE"
	debtExtra = "DEBT_EXTRA"
	goals     = "GOALS"
)

type projectionMonth struct {
	MonthPlan
	positions                      []debtcalc.Projection
	events                         []Event
	override                       Override
	overrideIndex                  int
	contributions                  map[string]money.Money
	capacity, extra, discretionary money.Money
	beforeBudget                   money.Money
	discretionaryCut               bool
	requiredOpening, mandatoryNet  int64
	dailyNet                       []int64
	end                            string
}

func (m *projectionMonth) warn(code string) {
	m.Warnings = include(m.Warnings, code)
}

func include(list []string, code string) []string {
	if !slices.Contains(list, code) {
		return append(list, code)
	}
	return list
}

func validAmounts(values ...*money.Money) bool {
	for _, v := range values {
		if v != nil && v.Kopecks() < 0 {
			return false
		}
	}
	return true
}

func choose(base money.Money, override *money.Money) money.Money {
	if override != nil {
		return *override
	}
	return base
}

func prepare(in Input, opts Options) ([]projectionMonth, []Goal, []string, error) {
	date, err := time.Parse(time.DateOnly, in.AsOf)
	if err != nil || date.Year() < 1 || date.IsZero() || len(in.Months) != opts.Horizon ||
		!validAmounts(&in.Reserve.Allocated, &in.Reserve.TargetAmount, &in.Reserve.EssentialMonthly) {
		return nil, nil, nil, ErrInvalid
	}
	if !slices.Contains([]int{1, 3, 6, 12}, opts.Horizon) {
		return nil, nil, nil, validation.Field(ErrInvalid, "horizon", validation.OutOfRange)
	}
	if opts.MinFree.Kopecks() < 0 {
		return nil, nil, nil, validation.Field(ErrInvalid, "min_free", validation.NonNegative)
	}
	order, err := allocationOrder(opts.Order)
	if err != nil {
		return nil, nil, nil, err
	}
	targets, ids, err := prepareGoals(in, opts.Goals)
	if err != nil {
		return nil, nil, nil, err
	}
	overrides, err := indexOverrides(in, opts.Overrides)
	if err != nil {
		return nil, nil, nil, err
	}
	months := make([]projectionMonth, opts.Horizon)
	first := time.Date(date.Year(), date.Month(), 1, 0, 0, 0, 0, time.UTC)
	for i, src := range in.Months {
		end := first.AddDate(0, i+1, -1)
		if end.Year() > 9999 || src.Month != end.Format("2006-01") {
			return nil, nil, nil, ErrInvalid
		}
		m := &months[i]
		m.end = end.Format(time.DateOnly)
		if idx, ok := overrides[src.Month]; ok {
			m.overrideIndex = idx
			m.override = opts.Overrides[idx]
		}
		if err := m.setContributions(ids); err != nil {
			return nil, nil, nil, validation.Prefix(err, validation.Index("overrides", m.overrideIndex))
		}
		m.MonthPlan = MonthPlan{Month: src.Month, MinFree: choose(opts.MinFree, m.override.MinFree),
			Goals: []GoalContribution{}, Warnings: append([]string{}, src.Warnings...), Alternatives: []string{},
			ForecastSource: src.ForecastSource, CategoryExcess: []CategoryExcess{}}
	}
	return months, targets, order, nil
}

func prepareGoals(in Input, overrides []GoalOverride) ([]Goal, map[string]int, error) {
	targets := slices.Clone(in.Goals)
	ids := make(map[string]int, len(targets))
	for i, g := range targets {
		if _, ok := ids[g.ID]; ok || g.ID == "" || g.Priority < 1 || g.Priority > 100 {
			return nil, nil, ErrInvalid
		}
		ids[g.ID] = i
	}
	seen := make(map[string]bool)
	for index, o := range overrides {
		i, ok := ids[o.GoalID]
		switch {
		case !ok:
			return nil, nil, validation.Field(ErrInvalid, validation.Index("goals", index)+".goal_id", validation.Invalid)
		case seen[o.GoalID]:
			return nil, nil, validation.Field(ErrInvalid, validation.Index("goals", index)+".goal_id", validation.Duplicate)
		case o.TargetDate == nil && o.TargetAmount == nil && o.Priority == nil:
			return nil, nil, validation.Field(ErrInvalid, validation.Index("goals", index), validation.Required)
		}
		if err := o.validate(); err != nil {
			return nil, nil, validation.Prefix(err, validation.Index("goals", index))
		}
		seen[o.GoalID] = true
		g := &targets[i]
		g.TargetAmount = choose(g.TargetAmount, o.TargetAmount)
		if o.TargetDate != nil {
			g.TargetDate = *o.TargetDate
		}
		if o.Priority != nil {
			g.Priority = *o.Priority
		}
	}
	slices.SortFunc(targets, func(a, b Goal) int {
		return cmp.Or(cmp.Compare(a.Priority, b.Priority), strings.Compare(a.TargetDate, b.TargetDate), strings.Compare(a.ID, b.ID))
	})
	return targets, ids, nil
}

func (m *projectionMonth) compose(src MonthInput, index int) error {
	if !validAmounts(src.IncomeEstimate, src.EssentialEstimate, src.DiscretionaryEstimate, src.Budget, &src.DebtExtra, &src.DebtCapacity) {
		return ErrInvalid
	}
	switch index {
	case 0:
		m.Uncertainty = "CURRENT"
	case 1:
		m.Uncertainty = "NEXT"
	default:
		m.Uncertainty = "EXTRAPOLATED_" + strconv.Itoa(index+1)
		m.warn("EXTRAPOLATED")
	}
	if m.ForecastSource == "" {
		m.ForecastSource = "SCHEDULE_ONLY"
	}
	if m.override.Month != "" {
		m.warn("MANUAL_OVERRIDE")
	}
	if src.EssentialEstimate == nil && m.override.Essential == nil || src.DiscretionaryEstimate == nil && m.override.Discretionary == nil {
		m.warn("INCOMPLETE_EXPENSE_FORECAST")
	}
	m.events = slices.Clone(src.Events)
	slices.SortStableFunc(m.events, func(a, b Event) int {
		return strings.Compare(a.Date, b.Date)
	})
	seen := make(map[[2]string]bool)
	for _, e := range m.events {
		day, err := time.Parse(time.DateOnly, e.Date)
		key := [2]string{e.Date, e.ID}
		if err != nil || day.Year() < 1 || day.IsZero() || e.Date > m.end || index > 0 && e.Date[:7] != m.Month ||
			e.ID != "" && seen[key] || e.Amount.Kopecks() < 0 || e.Charges.Kopecks() < 0 || e.Charges.Compare(e.Amount) > 0 ||
			e.Kind != Debt && !e.Charges.IsZero() {
			return ErrInvalid
		}
		seen[key] = true
		var dst *money.Money
		switch e.Kind {
		case Income:
			dst = &m.Income
		case Essential:
			dst = &m.Essential
		case Discretionary:
			dst = &m.discretionary
		case Debt:
			dst = &m.DebtMinimum
			m.Charges, err = m.Charges.Add(e.Charges)
			if err != nil {
				return err
			}
		default:
			return ErrInvalid
		}
		*dst, err = dst.Add(e.Amount)
		if err != nil {
			return err
		}
	}
	if m.override.Income != nil {
		if m.override.Income.Compare(m.Income) < 0 {
			m.warn("INCOME_BELOW_SCHEDULE")
		}
		m.Income = *m.override.Income
	} else if src.IncomeEstimate != nil && src.IncomeEstimate.Compare(m.Income) > 0 {
		m.Income = *src.IncomeEstimate
	}
	if m.override.Essential != nil && m.override.Essential.Compare(m.Essential) < 0 {
		m.warn("MANDATORY_EXPENSE_PROTECTED")
	}
	if value := choose(choose(m.Essential, src.EssentialEstimate), m.override.Essential); value.Compare(m.Essential) > 0 {
		m.Essential = value
	}
	if src.DiscretionaryEstimate != nil && src.DiscretionaryEstimate.Compare(m.discretionary) > 0 {
		m.discretionary = *src.DiscretionaryEstimate
	}
	m.discretionary = choose(m.discretionary, m.override.Discretionary)
	m.extra = choose(src.DebtExtra, m.override.DebtExtra)
	m.capacity = src.DebtCapacity
	m.mandatoryNet = m.Income.Kopecks() - m.Essential.Kopecks() - m.DebtMinimum.Kopecks()
	m.prepareDatedFlows()
	m.beforeBudget = m.discretionary
	return m.budgets(src)
}

func dayIndex(date string) int {
	day, _ := strconv.Atoi(date[8:])
	return day - 1
}

func (m *projectionMonth) prepareDatedFlows() {
	m.dailyNet = make([]int64, dayIndex(m.end)+1)
	incomeLeft := m.Income.Kopecks()
	var net int64
	for i, e := range m.events {
		var delta int64
		switch e.Kind {
		case Income:
			delta = min(incomeLeft, e.Amount.Kopecks())
			incomeLeft -= delta
		case Essential, Debt:
			delta = -e.Amount.Kopecks()
		}
		day := 0
		if e.Date[:7] == m.Month {
			day = dayIndex(e.Date)
		}
		m.dailyNet[day] += delta
		net += delta
		if i+1 == len(m.events) || e.Date != m.events[i+1].Date {
			m.requiredOpening = max(m.requiredOpening, -net)
		}
	}
	for day := 1; day < len(m.dailyNet); day++ {
		m.dailyNet[day] += m.dailyNet[day-1]
	}
}

func (m *projectionMonth) budgets(src MonthInput) error {
	if src.Budget != nil {
		available := src.Budget.Kopecks() - src.ActualExpenses.Kopecks() - m.Essential.Kopecks() - m.Charges.Kopecks()
		if excess := m.discretionary.Kopecks() - available; excess > 0 {
			var err error
			m.BudgetExcess, err = money.FromKopecks(excess)
			if err != nil {
				return err
			}
			m.warn("BUDGET_EXCEEDED")
			m.discretionaryCut = m.discretionary.IsPositive()
			m.discretionary = positive(available)
		}
	}
	amounts, err := src.CategorySpending(m.override.CategoryCaps)
	if err != nil {
		return validation.Prefix(err, validation.Index("overrides", m.overrideIndex))
	}
	for _, c := range src.Categories {
		excess := amounts[c.Subject()].Kopecks() - c.Limit.Kopecks()
		if excess > 0 {
			amount, err := money.FromKopecks(excess)
			if err != nil {
				return err
			}
			m.CategoryExcess = append(m.CategoryExcess, CategoryExcess{c.SystemCode, c.UserCategoryID, amount})
			m.warn("CATEGORY_LIMIT_EXCEEDED")
		}
	}
	return nil
}

func (src MonthInput) CategorySpending(overrides []CategoryCap) (map[string]money.Money, error) {
	caps := make(map[string]int64, len(overrides))
	for i, c := range overrides {
		if _, ok := caps[c.Subject]; ok {
			return nil, validation.Field(ErrInvalid, validation.Index("category_caps", i)+".subject", validation.Duplicate)
		}
		if c.Subject == "" {
			return nil, validation.Field(ErrInvalid, validation.Index("category_caps", i)+".subject", validation.Required)
		}
		if c.Amount.Kopecks() < 0 {
			return nil, validation.Field(ErrInvalid, validation.Index("category_caps", i)+".amount", validation.NonNegative)
		}
		caps[c.Subject] = c.Amount.Kopecks()
	}
	scheduled := make(map[[2]string]int64)
	for _, e := range src.Events {
		if e.Kind == Income || e.SystemCode == "" {
			continue
		}
		amount := e.Amount
		if e.Kind == Debt {
			amount = e.Charges
		}
		scheduled[[2]string{e.SystemCode, ""}] += amount.Kopecks()
		if e.UserCategoryID != "" {
			scheduled[[2]string{e.SystemCode, e.UserCategoryID}] += amount.Kopecks()
		}
	}
	amounts := make(map[string]money.Money, len(src.Categories))
	for _, c := range src.Categories {
		key := [2]string{c.SystemCode, c.UserCategoryID}
		if _, seen := amounts[c.Subject()]; c.SystemCode == "" || seen || c.Limit.Kopecks() < 0 || c.Estimate.Kopecks() < 0 {
			return nil, ErrInvalid
		}
		estimate := c.Estimate.Kopecks()
		if cap, ok := caps[c.Subject()]; ok {
			estimate = min(estimate, max(0, cap-c.Actual.Kopecks()))
			delete(caps, c.Subject())
		}
		amount, err := money.FromKopecks(c.Actual.Kopecks() + max(scheduled[key], estimate))
		if err != nil {
			return nil, err
		}
		amounts[c.Subject()] = amount
	}
	if len(caps) > 0 {
		for i, c := range overrides {
			if _, missing := caps[c.Subject]; missing {
				return nil, validation.Field(ErrInvalid, validation.Index("category_caps", i)+".subject", validation.Invalid)
			}
		}
	}
	return amounts, nil
}
