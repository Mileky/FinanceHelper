package plans

import (
	"context"
	"slices"
	"time"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/application/funds"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
	"FinanceHelperBackend/internal/platform/validation"
)

const monthFormat = "2006-01"

func (v *Snapshot) source(kind, key string, revision int64) {
	v.Sources = append(v.Sources, Source{Kind: kind, Key: key, Revision: revision})
}

func (u session) snapshot(ctx context.Context, in PlanInput) (*Snapshot, error) {
	return u.capture(ctx, basis{Horizon: in.Options.Horizon, DebtScenarioID: in.DebtScenarioID})
}

func (u session) capture(ctx context.Context, key basis) (*Snapshot, error) {
	if snap := u.cache[key]; snap != nil {
		return snap, nil
	}
	if !supported(key.Horizon) {
		return nil, validation.Field(daily.ErrInvalid, "options.horizon", validation.OutOfRange)
	}
	if key.DebtScenarioID != "" && !ledger.ValidID(key.DebtScenarioID) {
		return nil, validation.Field(daily.ErrInvalid, "debt_scenario_id", validation.InvalidID)
	}
	start, err := time.Parse(monthFormat, u.Today[:7])
	if err != nil {
		return nil, daily.ErrInvalid
	}
	v := &Snapshot{
		Input: plancalc.Input{AsOf: u.Today, Goals: []plancalc.Goal{}, Months: make([]plancalc.MonthInput, key.Horizon)},
		Debts: []Projection{}, Sources: []Source{}, ForecastVersions: []string{},
	}
	for i := range v.Input.Months {
		v.Input.Months[i] = plancalc.MonthInput{
			Month: start.AddDate(0, i, 0).Format(monthFormat), Events: []plancalc.Event{},
			Categories: []plancalc.CategoryLimit{}, Warnings: []string{},
		}
	}
	v.source("TIMEZONE", u.BusinessTimezone(), 1)
	if err := u.balances(ctx, v); err != nil {
		return nil, err
	}
	if err := u.forecasts(ctx, v, start); err != nil {
		return nil, err
	}
	until := start.AddDate(0, key.Horizon, 0)
	if err := u.commitments(ctx, v, until); err != nil {
		return nil, err
	}
	if key.DebtScenarioID != "" {
		if err := u.applyScenario(ctx, v, key); err != nil {
			return nil, err
		}
	}
	u.cache[key] = v
	return v, nil
}

func (u session) balances(ctx context.Context, v *Snapshot) error {
	state, err := u.ports.Funds.Read(ctx, u.Owner, u.Today)
	if err != nil {
		return err
	}
	v.Accounts, v.LedgerSequence, err = u.ports.Store.Cash(ctx, u.Owner)
	if err != nil {
		return err
	}
	for i := range v.Accounts {
		a := &v.Accounts[i]
		a.Reserved = state.Reserved[a.ID]
		net, err := a.Balance.Sub(a.Reserved)
		if err != nil {
			return err
		}
		if net.IsPositive() {
			a.Available = net
		}
		if err := add(&v.Input.FreeCash, net); err != nil {
			return err
		}
	}
	for _, g := range state.Goals {
		if g.Status != funds.Active {
			continue
		}
		v.source("GOAL", g.ID, g.Revision)
		v.Input.Goals = append(v.Input.Goals, plancalc.Goal{
			ID: g.ID, Name: g.Name, TargetDate: g.TargetDate,
			TargetAmount: g.TargetAmount, Allocated: g.Allocated, Priority: g.Priority,
		})
	}
	r := state.Reserve
	v.source("RESERVE", "reserve", r.Revision)
	v.Input.Reserve = plancalc.Reserve{
		Enabled: r.Enabled, TargetAmount: r.TargetAmount, Allocated: r.Allocated,
		EssentialMonthly: r.EssentialMonthly, Priority: r.Priority,
	}
	return nil
}

func add(dst *money.Money, amount money.Money) error {
	value, err := dst.Add(amount)
	if err != nil {
		return err
	}
	*dst = value
	return nil
}

func warn(m *plancalc.MonthInput, code string) {
	if !slices.Contains(m.Warnings, code) {
		m.Warnings = append(m.Warnings, code)
	}
}

func floorSub(a, b money.Money) money.Money {
	if a.Compare(b) <= 0 {
		return money.Money{}
	}
	left, _ := a.Sub(b)
	return left
}

type actuals struct {
	income, expenses, debt, essential, optional money.Money
	byCategory                                  map[string]money.Money
}

func aggregate(flows []Flow, include func(string) bool) (actuals, error) {
	a := actuals{byCategory: make(map[string]money.Money)}
	for _, f := range flows {
		if !include(f.Month) {
			continue
		}
		switch f.Kind {
		case "INCOME":
			if err := add(&a.income, f.Amount); err != nil {
				return a, err
			}
		case "PAYMENT":
			if err := add(&a.debt, f.Amount); err != nil {
				return a, err
			}
		default:
			if err := add(&a.expenses, f.Amount); err != nil {
				return a, err
			}
			if f.Kind != "CHARGES" {
				dst := &a.optional
				if f.Necessity {
					dst = &a.essential
				}
				if err := add(dst, f.Amount); err != nil {
					return a, err
				}
			}
			for _, code := range []string{f.SystemCode, f.UserCategoryID} {
				if code == "" {
					continue
				}
				value, err := a.byCategory[code].Add(f.Amount)
				if err != nil {
					return a, err
				}
				a.byCategory[code] = value
			}
		}
	}
	return a, nil
}

func (u session) forecasts(ctx context.Context, v *Snapshot, start time.Time) error {
	from := start.AddDate(0, -3, 0).Format(time.DateOnly)
	flows, err := u.ports.Store.CashFlows(ctx, u.Owner, from, u.Today)
	if err != nil {
		return err
	}
	history, err := aggregate(flows, func(month string) bool { return month < u.Today[:7] })
	if err != nil {
		return err
	}
	for _, f := range flows {
		if u.protectedCategories != nil && (f.Necessity || f.Kind == "CHARGES") {
			u.protectedCategories[f.SystemCode] = true
			u.protectedCategories[f.UserCategoryID] = true
		}
	}
	hasHistory := slices.ContainsFunc(flows, func(f Flow) bool {
		return f.Month < u.Today[:7] && f.Kind == "EXPENSE"
	})
	for i := range v.Input.Months {
		m := &v.Input.Months[i]
		actual, err := aggregate(flows, func(month string) bool { return month == m.Month })
		if err != nil {
			return err
		}
		m.ActualIncome, m.ActualExpenses, m.ActualDebt = actual.income, actual.expenses, actual.debt
		if hasHistory {
			essential := remainingEstimate(history.essential, actual.essential)
			optional := remainingEstimate(history.optional, actual.optional)
			m.EssentialEstimate, m.DiscretionaryEstimate = &essential, &optional
			m.ForecastSource = "HISTORY_3M"
		}
		if i < 2 && u.ports.Forecasts != nil {
			prediction, err := u.ports.Forecasts.Lookup(ctx, u.Owner, u.Today, m.Month, v.LedgerSequence)
			if ctx.Err() != nil {
				return ctx.Err()
			}
			if err != nil || prediction == nil || prediction.Version == "" ||
				prediction.Essential.Kopecks() < 0 || prediction.Discretionary.Kopecks() < 0 {
				warn(m, "FORECAST_UNAVAILABLE")
			} else {
				m.EssentialEstimate = &prediction.Essential
				m.DiscretionaryEstimate = &prediction.Discretionary
				m.ForecastSource = "ML"
				v.ForecastVersions = append(v.ForecastVersions, m.Month+"@"+prediction.Version)
			}
		}
		if err := u.budget(ctx, v, i, actual, history); err != nil {
			return err
		}
	}
	return nil
}

func remainingEstimate(threeMonths, spent money.Money) money.Money {
	avg, _ := money.FromKopecks((max(threeMonths.Kopecks(), 0) + 1) / 3)
	if spent.IsPositive() {
		return floorSub(avg, spent)
	}
	return avg
}

func (u session) budget(ctx context.Context, v *Snapshot, i int, actual, history actuals) error {
	m := &v.Input.Months[i]
	state, err := u.ports.Budgets.Current(ctx, u.Owner, m.Month)
	if err != nil {
		return err
	}
	b := state.Approved
	if b == nil {
		return nil
	}
	m.Budget = &b.TotalLimit
	v.source("BUDGET", m.Month, b.Revision)
	for _, limit := range b.Limits {
		c := limit.Category
		id := c.UserCategoryID
		if id == "" {
			id = c.SystemCode
		}
		m.Categories = append(m.Categories, plancalc.CategoryLimit{
			SystemCode: c.SystemCode, UserCategoryID: c.UserCategoryID,
			Limit: limit.Amount, Actual: actual.byCategory[id],
			Estimate: remainingEstimate(history.byCategory[id], actual.byCategory[id]),
		})
	}
	return nil
}
