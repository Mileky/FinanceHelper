package indicators

import (
	"context"
	"errors"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	debtdb "FinanceHelperBackend/internal/debts/infrastructure/postgres"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/application/funds"
	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
	budgetdb "FinanceHelperBackend/internal/planning/infrastructure/postgres/budgets"
	fundsdb "FinanceHelperBackend/internal/planning/infrastructure/postgres/funds"
	plandb "FinanceHelperBackend/internal/planning/infrastructure/postgres/plans"
)

const (
	Funded           = "FUNDED"
	Ahead            = "AHEAD"
	OnTrack          = "ON_TRACK"
	AtRisk           = "AT_RISK"
	Late             = "LATE"
	NoCapacity       = "NO_CAPACITY"
	InsufficientData = "INSUFFICIENT_DATA"
)

type GoalForecast struct {
	AsOf             string           `json:"as_of"`
	Source           string           `json:"source"`
	Status           string           `json:"status"`
	Reason           string           `json:"reason"`
	Assumptions      []string         `json:"assumptions"`
	TargetAmount     money.Money      `json:"target_amount"`
	TargetDate       string           `json:"target_date"`
	MonthlyRequired  money.Money      `json:"monthly_required"`
	MonthlyAvailable *money.Money     `json:"monthly_available"`
	ProjectedDate    string           `json:"projected_date,omitempty"`
	Shortfall        *money.Money     `json:"shortfall"`
	Alternatives     []ForecastOption `json:"alternatives"`
}

func GoalForecasts(ctx context.Context, tx pgx.Tx, owner, today string) ([]Goal, error) {
	state, err := fundsdb.New(tx).Read(ctx, owner, today)
	if err != nil {
		return nil, err
	}
	v, err := plandb.New(tx).LatestPlan(ctx, owner)
	if err != nil && !errors.Is(err, daily.ErrNotFound) {
		return nil, err
	}
	r := Report{AsOf: today, Goals: goals(state.Goals, v)}
	if err := r.forecastGoals(ctx, tx, owner, state, v, false); err != nil {
		return nil, err
	}
	return r.Goals, nil
}

type snapshotFunds struct{ state funds.State }

func (s snapshotFunds) Read(context.Context, string, string) (funds.State, error) {
	return s.state, nil
}

func (r *Report) forecastGoals(ctx context.Context, tx pgx.Tx, owner string, state funds.State, v plans.Version, explain bool) error {
	if len(r.Goals) == 0 {
		if len(v.Snapshot.Input.Goals) > 0 {
			r.changed()
		}
		return nil
	}
	ports := plans.Ports{Store: plandb.New(tx), Budgets: budgetdb.New(tx), Funds: snapshotFunds{state}, Debts: debtdb.New(tx)}
	live, err := plans.GoalBasis(ctx, ports, owner, r.AsOf)
	if err == nil {
		err = r.projectGoals(*live, v, explain)
	}
	if errors.Is(err, plancalc.ErrInvalid) || errors.Is(err, money.ErrRange) || errors.Is(err, daily.ErrConflict) || errors.Is(err, daily.ErrInvalid) {
		for i := range r.Goals {
			g := &r.Goals[i]
			g.Forecast = baseForecast(*g, r.AsOf, v.ID != "")
			g.Forecast.Reason = "INCOMPLETE_PROJECTION"
			if g.Missing.IsZero() {
				g.Forecast.funded()
			}
		}
		return nil
	}
	return err
}

func (r *Report) changed() {
	if !slices.Contains(r.Warnings, "PLAN_SNAPSHOT_CHANGED") {
		r.Warnings = append(r.Warnings, "PLAN_SNAPSHOT_CHANGED")
	}
}

func (r *Report) projectGoals(live plans.Snapshot, approved plans.Version, explain bool) error {
	in := projectionInput(live.Input, approved)
	opts := plans.GoalParameters(in, approved)
	calculate := plancalc.EvaluateAllocation
	if explain {
		calculate = plancalc.Calculate
	}
	result, err := calculate(in, opts.Options)
	if err != nil {
		return err
	}
	byID := make(map[string]plancalc.GoalProjection, len(result.Goals))
	for _, g := range result.Goals {
		byID[g.GoalID] = g
	}
	basis := conditions(live, in.Months[len(in.Months)-1].Month)
	past := approved.Snapshot.Input
	var old, now GoalConditions
	if len(past.Months) > 0 && len(past.AsOf) >= 7 {
		end := past.Months[len(past.Months)-1].Month
		old = conditions(approved.Snapshot, end)
		now = conditions(live, end)
		if now.Change(old) != "" {
			r.changed()
		}
	}
	previous := make(map[string]plancalc.Goal, len(past.Goals))
	active := make(map[string]plancalc.Goal, len(in.Goals))
	for _, g := range past.Goals {
		previous[g.ID] = g
	}
	for _, g := range in.Goals {
		active[g.ID] = g
	}
	for i := range r.Goals {
		g := &r.Goals[i]
		current, ok := active[g.ID]
		if !ok {
			current = plancalc.Goal{ID: g.ID, TargetAmount: g.TargetAmount, TargetDate: g.TargetDate, Allocated: g.Allocated, Priority: g.Priority}
		}
		g.Conditions = basis.goal(current)
		f := baseForecast(*g, r.AsOf, approved.ID != "")
		p, projected := byID[g.ID]
		switch {
		case g.Missing.IsZero() || g.Status == funds.Achieved:
			f.funded()
		case projected:
			f.fill(live, p, result)
			if explain && f.Status != InsufficientData {
				f.Alternatives = alternatives(in, opts, result, p)
			}
		}
		g.Forecast = f
		if approved.ID == "" {
			continue
		}
		c := &GoalComparison{PlanID: approved.ID, Revision: approved.Revision, AsOf: past.AsOf}
		g.PlanComparison = c
		before, known := previous[g.ID]
		switch {
		case !known && g.Status == funds.Active:
			c.Reason = "NOT_IN_PLAN"
		case known:
			c.Reason = now.goal(current).Change(old.goal(before))
			if c.Reason == "" && past.AsOf != r.AsOf {
				c.Reason = "DATE_CHANGED"
			}
		}
		c.Changed = c.Reason != ""
		if c.Changed {
			r.changed()
		}
		if len(approved.Result.Months) > 0 {
			c.MonthlyAvailable = available(approved.Result.Months[0], g.ID)
		}
		if g.PlanProjection != nil && g.PlanProjection.ProjectedDate != "" && f.ProjectedDate != "" {
			from, err := time.Parse(time.DateOnly, g.PlanProjection.ProjectedDate)
			to, err2 := time.Parse(time.DateOnly, f.ProjectedDate)
			if err == nil && err2 == nil {
				d := 12*(to.Year()-from.Year()) + int(to.Month()) - int(from.Month())
				c.MonthShift = &d
			}
		}
	}
	return nil
}

func baseForecast(g Goal, today string, approved bool) GoalForecast {
	f := GoalForecast{AsOf: today, TargetAmount: g.TargetAmount, TargetDate: g.TargetDate,
		MonthlyRequired: g.MonthlyRequired, Source: "LOCAL", Status: InsufficientData,
		Reason: "NO_CASH_FLOW_DATA", Assumptions: []string{"KNOWN_OBLIGATIONS_ONLY", "NO_UNSCHEDULED_INCOME"}, Alternatives: []ForecastOption{}}
	if approved {
		f.Source = "LOCAL_WITH_APPROVED_OPTIONS"
	} else {
		f.Assumptions = append(f.Assumptions, "NO_APPROVED_PLAN")
	}
	return f
}

func (f *GoalForecast) funded() {
	f.Status, f.Reason, f.ProjectedDate = Funded, "TARGET_REACHED", f.AsOf
	f.MonthlyAvailable, f.Shortfall = &money.Money{}, &money.Money{}
}

func (f *GoalForecast) fill(live plans.Snapshot, p plancalc.GoalProjection, result plancalc.Result) {
	in := live.Input
	f.TargetAmount, f.TargetDate, f.MonthlyRequired = p.TargetAmount, p.TargetDate, p.MonthlyRequired
	unknown, uncertain, history, scheduled, hasIncome := false, false, false, false, false
	for i, m := range result.Months {
		if p.ProjectedDate != "" && m.Month > p.ProjectedDate[:7] {
			break
		}
		if m.Income.IsPositive() {
			hasIncome = true
		}
		if m.ForecastSource == "HISTORY_3M" {
			history = true
		}
		for _, e := range in.Months[i].Events {
			scheduled = true
			if strings.Contains(e.Source, "ESTIMATED") {
				uncertain = true
			}
		}
		for _, code := range m.Warnings {
			switch code {
			case "MANUAL_OVERRIDE", "INCOMPLETE_EXPENSE_FORECAST":
				if !slices.Contains(f.Assumptions, code) {
					f.Assumptions = append(f.Assumptions, code)
				}
			case "UNKNOWN_DEBT_MINIMUM", "UNKNOWN_DEBT_ALLOCATION", "REVIEW_DEBT_TERMS":
				unknown = true
			case "PAST_INCOME_EXCLUDED", "REPEATED_MONTHLY_MINIMUM", "FUTURE_SHORTFALL":
				uncertain = true
			}
		}
	}
	if history {
		f.Assumptions = append(f.Assumptions, "HISTORY_3M")
	}
	if scheduled {
		f.Assumptions = append(f.Assumptions, "SCHEDULED_FLOWS")
	}
	if unknown {
		f.Reason = "UNKNOWN_DEBT_TERMS"
		return
	}
	if !hasIncome && (len(live.Accounts) == 0 || !in.FreeCash.IsPositive() && !history && !scheduled &&
		len(in.Debts) == 0 && !slices.Contains(f.Assumptions, "MANUAL_OVERRIDE")) {
		return
	}
	f.ProjectedDate = p.ProjectedDate
	amount := available(result.Months[0], p.GoalID)
	f.MonthlyAvailable, f.Shortfall = &amount, &p.Shortfall
	if p.ProjectedDate != "" && p.ProjectedDate[:7] > result.Months[len(result.Months)-1].Month {
		f.Assumptions = append(f.Assumptions, "BEYOND_HORIZON")
		uncertain = true
	}
	switch {
	case p.ProjectedDate == "" && p.ProjectedAmount == p.Allocated:
		f.Status, f.Reason = NoCapacity, "NO_FREE_FUNDS"
	case p.ProjectedDate == "":
		f.Status, f.Reason = InsufficientData, "NO_RECURRING_SURPLUS"
	case p.ProjectedDate > p.TargetDate || p.Shortfall.IsPositive():
		f.Status, f.Reason = Late, "CONTRIBUTION_BELOW_REQUIRED"
	case uncertain || history:
		f.Status, f.Reason = AtRisk, "UNCERTAIN_FLOWS"
	case p.ProjectedDate < p.TargetDate:
		f.Status, f.Reason = Ahead, "EARLY_COMPLETION"
	default:
		f.Status, f.Reason = OnTrack, "ON_SCHEDULE"
	}
}
