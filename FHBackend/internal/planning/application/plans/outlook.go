package plans

import (
	"cmp"
	"slices"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/intelligence/forecast"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

type Outlook struct {
	InputBasis  string        `json:"-"`
	ID          string        `json:"id,omitempty"`
	Method      string        `json:"method"`
	AsOf        string        `json:"as_of"`
	GeneratedAt time.Time     `json:"generated_at"`
	Stale       bool          `json:"stale"`
	Basis       string        `json:"basis"`
	History     []Observation `json:"history"`
	Months      []Estimate    `json:"months"`
}

type Observation struct {
	Month    string      `json:"month"`
	Income   money.Money `json:"income"`
	Expenses money.Money `json:"expenses"`
}
type CategoryEstimate struct {
	Code      string      `json:"code"`
	Actual    money.Money `json:"actual"`
	Scheduled money.Money `json:"scheduled"`
	Estimate  money.Money `json:"estimate"`
}
type ComparisonActual struct {
	Income   money.Money `json:"income"`
	Expenses money.Money `json:"expenses"`
}
type ExpenseInterval struct {
	Lower money.Money `json:"lower"`
	Upper money.Money `json:"upper"`
}
type Estimate struct {
	ExpenseInterval   *ExpenseInterval   `json:"expense_interval,omitempty"`
	Month             string             `json:"month"`
	Income            money.Money        `json:"income"`
	Expenses          money.Money        `json:"expenses"`
	ActualIncome      money.Money        `json:"actual_income"`
	ActualExpenses    money.Money        `json:"actual_expenses"`
	ScheduledIncome   money.Money        `json:"scheduled_income"`
	RemainingIncome   money.Money        `json:"remaining_income"`
	RemainingExpenses money.Money        `json:"remaining_expenses"`
	Essential         money.Money        `json:"essential"`
	Optional          money.Money        `json:"optional"`
	Debt              money.Money        `json:"debt"`
	Charges           money.Money        `json:"charges"`
	Opening           money.Money        `json:"opening"`
	Closing           money.Money        `json:"closing"`
	Budget            *money.Money       `json:"budget,omitempty"`
	Categories        []CategoryEstimate `json:"categories"`
	IncomeSource      string             `json:"income_source"`
	ExpenseSource     string             `json:"expense_source"`
	Warnings          []string           `json:"warnings"`
	Actual            *ComparisonActual  `json:"actual,omitempty"`
}

const outlookMethod = "history-3m.v1"
const monthlyMethod = "monthly.v2"

type series struct {
	code      string
	mandatory bool
}
type samples struct {
	income   [3]int64
	expenses map[series][3]int64
	observed [3]bool
}

func makeOutlook(input plancalc.Input, flows []Flow, at time.Time) (Outlook, error) {
	return calculateOutlook(input, flows, at, nil)
}

func calculateOutlook(input plancalc.Input, flows []Flow, at time.Time, predictions []forecast.Estimate) (Outlook, error) {
	if len(input.AsOf) < 7 || len(input.Months) < 2 {
		return Outlook{}, plancalc.ErrInvalid
	}
	start, err := time.Parse(monthFormat, input.AsOf[:7])
	if err != nil {
		return Outlook{}, err
	}
	run := Outlook{Method: outlookMethod, AsOf: input.AsOf, GeneratedAt: at.UTC()}
	sample := samples{expenses: make(map[series][3]int64)}
	for i := range 3 {
		period := start.AddDate(0, i-3, 0).Format(monthFormat)
		a, err := aggregate(flows, func(month string) bool { return period == month })
		if err != nil {
			return Outlook{}, err
		}
		run.History = append(run.History, Observation{period, a.income, a.expenses})
		sample.income[i] = a.income.Kopecks()
		for _, f := range flows {
			if f.Month != period || f.Kind != "EXPENSE" && f.Kind != "REFUND" {
				continue
			}
			if f.Kind == "EXPENSE" {
				sample.observed[i] = true
			}
			key := series{f.SystemCode, f.Necessity}
			values := sample.expenses[key]
			values[i] += f.Amount.Kopecks()
			if _, err := money.FromKopecks(values[i]); err != nil {
				return Outlook{}, err
			}
			sample.expenses[key] = values
		}
	}
	opening := input.FreeCash
	for _, month := range input.Months[:2] {
		var prediction *forecast.Estimate
		for i := range predictions {
			if predictions[i].From[:7] == month.Month {
				prediction = &predictions[i]
				run.Method = monthlyMethod
			}
		}
		e, err := estimateMonth(month, opening, sample, flows, prediction)
		if err != nil {
			return Outlook{}, err
		}
		run.Months = append(run.Months, e)
		opening = e.Closing
	}
	return run, nil
}

func estimateMonth(m plancalc.MonthInput, opening money.Money, sample samples, flows []Flow, prediction *forecast.Estimate) (Estimate, error) {
	e := Estimate{Month: m.Month, ActualIncome: m.ActualIncome, ActualExpenses: m.ActualExpenses, Opening: opening, Budget: m.Budget,
		Warnings: m.Warnings, Categories: []CategoryEstimate{}, IncomeSource: "INSUFFICIENT", ExpenseSource: "INSUFFICIENT"}
	actual, scheduled := map[series]int64{}, map[series]int64{}
	cats := map[string]*CategoryEstimate{}
	category := func(code string) *CategoryEstimate {
		if cats[code] == nil {
			cats[code] = &CategoryEstimate{Code: code}
		}
		return cats[code]
	}
	for _, f := range flows {
		if f.Month != m.Month || f.Kind == "INCOME" || f.Kind == "PAYMENT" {
			continue
		}
		if err := add(&category(f.SystemCode).Actual, f.Amount); err != nil {
			return e, err
		}
		if f.Kind != "CHARGES" {
			actual[series{f.SystemCode, f.Necessity}] += f.Amount.Kopecks()
		}
	}
	var future, due money.Money
	for _, event := range m.Events {
		switch event.Kind {
		case plancalc.Income:
			if err := add(&e.ScheduledIncome, event.Amount); err != nil {
				return e, err
			}
		case plancalc.Debt:
			if err := add(&e.Debt, event.Amount); err != nil {
				return e, err
			}
			if err := add(&e.Charges, event.Charges); err != nil {
				return e, err
			}
		case plancalc.Essential, plancalc.Discretionary:
			if prediction != nil {
				dst := &future
				if event.Date != "" && event.Date < prediction.From {
					dst = &due
				}
				if err := add(dst, event.Amount); err != nil {
					return e, err
				}
			}
			key := series{event.SystemCode, event.Kind == plancalc.Essential}
			scheduled[key] += event.Amount.Kopecks()
			if err := add(&category(key.code).Scheduled, event.Amount); err != nil {
				return e, err
			}
			e.ExpenseSource = "CALENDAR"
		}
	}
	incomes := sample.income
	slices.Sort(incomes[:])
	if e.ScheduledIncome.IsPositive() {
		e.IncomeSource = "CALENDAR"
	}
	if incomes[1] > 0 {
		e.IncomeSource = "HISTORY"
	}
	remaining := max(e.ScheduledIncome.Kopecks(), incomes[1]-e.ActualIncome.Kopecks())
	var err error
	e.RemainingIncome, err = money.FromKopecks(remaining)
	if err != nil {
		return e, err
	}
	count := 0
	for _, observed := range sample.observed {
		if observed {
			count++
		}
	}
	if prediction != nil {
		e.ExpenseSource = "HISTORY"
		e.ExpenseInterval, err = monthlyInterval(*prediction, e.ActualExpenses, due, future, e.Charges)
		if err != nil {
			return e, err
		}
		distributeExtra(floorSub(*prediction.Prediction, future), sample, actual, scheduled)
	} else if count >= 2 {
		e.ExpenseSource = "HISTORY"
		for key := range sample.expenses {
			if _, ok := scheduled[key]; !ok {
				scheduled[key] = 0
			}
		}
	}
	for key, floor := range scheduled {
		var predicted int64
		if prediction == nil && count >= 2 {
			values := sample.expenses[key]
			expected := (max(0, values[0]+values[1]+values[2]) + 1) / 3
			predicted = max(0, expected-max(0, actual[key]))
		}
		rest, err := money.FromKopecks(max(floor, predicted))
		if err != nil {
			return e, err
		}
		dst := &e.Optional
		if key.mandatory {
			dst = &e.Essential
		}
		if err = add(dst, rest); err != nil {
			return e, err
		}
		if err = add(&category(key.code).Estimate, rest); err != nil {
			return e, err
		}
	}
	if e.Charges.IsPositive() {
		if prediction == nil && count < 2 {
			e.ExpenseSource = "CALENDAR"
		}
		c := category("MANDATORY_PAYMENTS")
		if err := add(&c.Scheduled, e.Charges); err != nil {
			return e, err
		}
		if err := add(&c.Estimate, e.Charges); err != nil {
			return e, err
		}
	}
	for _, c := range cats {
		if err := add(&c.Estimate, c.Actual); err != nil {
			return e, err
		}
		if !c.Estimate.IsZero() || !c.Actual.IsZero() {
			e.Categories = append(e.Categories, *c)
		}
	}
	slices.SortFunc(e.Categories, func(a, b CategoryEstimate) int {
		return cmp.Or(b.Estimate.Compare(a.Estimate), cmp.Compare(a.Code, b.Code))
	})
	e.Income, err = e.ActualIncome.Add(e.RemainingIncome)
	if err != nil {
		return e, err
	}
	e.RemainingExpenses, err = money.FromKopecks(e.Essential.Kopecks() + e.Optional.Kopecks() + e.Charges.Kopecks())
	if err != nil {
		return e, err
	}
	e.Expenses, err = e.ActualExpenses.Add(e.RemainingExpenses)
	if err != nil {
		return e, err
	}
	e.Closing, err = money.FromKopecks(opening.Kopecks() + remaining - e.Essential.Kopecks() - e.Optional.Kopecks() - e.Debt.Kopecks())
	return e, err
}
