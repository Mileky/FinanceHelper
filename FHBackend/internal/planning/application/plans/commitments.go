package plans

import (
	"context"
	"errors"
	"slices"
	"time"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

type obligation struct {
	debt        debts.Debt
	balance     money.Money
	committed   money.Money
	through     string
	quoted      bool
	unallocated bool
}

func (u session) commitments(ctx context.Context, v *Snapshot, until time.Time) error {
	debtRows, err := u.ports.Debts.List(ctx, u.Owner)
	if err != nil {
		return err
	}
	positions := make([]*obligation, 0, len(debtRows))
	byID := make(map[string]*obligation)
	items := make(map[string]debts.Item)
	for _, d := range debtRows {
		if d.Closed {
			continue
		}
		rows, err := d.PlanningItems(u.Today)
		if err != nil {
			return err
		}
		p := &obligation{debt: d, balance: d.LedgerBalance}
		for _, row := range rows {
			p.through = max(p.through, row.DueDate)
			items[row.ID] = row
			if row.Source != "CALCULATED" {
				if err := add(&p.committed, principalOf(row)); err != nil {
					return err
				}
			}
		}
		if d.Kind == "CARD" {
			for _, f := range d.Facts {
				if f.Statement != nil && f.Statement.MinimumPayment != nil {
					p.through = max(p.through, f.Statement.DueDate)
				}
			}
		}
		v.source("DEBT", d.ID, d.Revision)
		v.Debts = append(v.Debts, Projection{DebtID: d.ID, Balance: d.LedgerBalance, LastDue: p.through})
		pricing, carry, err := d.PlanningPricing(u.Today, until.AddDate(0, 0, -1).Format(time.DateOnly), rows)
		if errors.Is(err, daily.ErrConflict) {
			warn(&v.Input.Months[0], "REVIEW_DEBT_TERMS")
		} else if err != nil {
			return err
		}
		v.Input.Debts = append(v.Input.Debts, plancalc.DebtBasis{DebtID: d.ID, Balance: d.LedgerBalance, Pricing: pricing, OpenInterest: carry})
		byID[d.ID] = p
		positions = append(positions, p)
	}
	scheduled, err := u.ports.Store.Scheduled(ctx, u.Owner, until)
	if err != nil {
		return err
	}
	for i := range v.Input.Months {
		m := &v.Input.Months[i]
		end := until.AddDate(0, i+1-len(v.Input.Months), -1).Format(time.DateOnly)
		for len(scheduled) > 0 && scheduled[0].Event.Date <= end {
			row := scheduled[0]
			scheduled = scheduled[1:]
			e := row.Event
			if e.Kind == plancalc.Income && e.Date < u.Today {
				warn(m, "PAST_INCOME_EXCLUDED")
				continue
			}
			if e.Kind == plancalc.Debt {
				e.DebtID = row.DebtID
				e.SystemCode = "MANDATORY_PAYMENTS"
				it, ok := items[row.InstallmentID]
				p := byID[row.DebtID]
				if p != nil && ok {
					if e.Amount != it.Remaining {
						return daily.ErrConflict
					}
					e.Source = "DEBT_" + it.Source
					principal := principalOf(it)
					if it.Split != nil {
						e.Charges = floorSub(e.Amount, principal)
					} else {
						p.unallocated = true
						warn(m, "UNKNOWN_DEBT_ALLOCATION")
					}
					if it.Source != "CALCULATED" {
						p.committed = floorSub(p.committed, principal)
					} else {
						e.ScheduledBalance = it.Balance
					}
					p.balance = floorSub(p.balance, principal)
					p.quoted = true
				}
			}
			v.source("CALENDAR", e.ID, row.Revision)
			m.Events = append(m.Events, e)
		}
		for j, position := range positions {
			if err := position.completeMonth(m, &v.Input.Debts[j], end, u.Today); err != nil {
				return err
			}
		}
	}
	return nil
}

func principalOf(row debts.Item) money.Money {
	if row.Split != nil {
		return row.Split.Principal
	}
	return row.Remaining
}

func (p *obligation) completeMonth(m *plancalc.MonthInput, basis *plancalc.DebtBasis, end, asOf string) error {
	terms := p.debt.PlanningTerms(end)
	period := plancalc.DebtPeriod{
		UnknownAllocation: p.unallocated,
		AllowExtra:        terms.AllowLower || terms.AllowShorten,
		Committed:         p.committed,
		Unscheduled:       !p.quoted && (p.through == "" || p.through[:7] < m.Month),
	}
	p.quoted = false
	p.unallocated = false
	if period.Unscheduled {
		period.Minimum = terms.MinimumPayment
		due, err := p.debt.UnscheduledMinimum(m.Month, asOf, p.balance, terms.MinimumPayment)
		if err != nil {
			return err
		}
		if due.Known {
			if m.Month == asOf[:7] {
				period.Minimum = &due.Remaining
			}
			p.balance = floorSub(p.balance, due.Remaining)
		}
	}
	basis.Periods = append(basis.Periods, period)
	if period.AllowExtra {
		return add(&m.DebtCapacity, floorSub(p.balance, p.committed))
	}
	return nil
}

func (u session) applyScenario(ctx context.Context, v *Snapshot, key basis) error {
	id := key.DebtScenarioID
	run, err := u.ports.Debts.Scenario(ctx, u.Owner, id)
	if err != nil {
		return err
	}
	if run.AcceptedStrategy == "" || run.CalculatorVersion != debtcalc.CalculatorVersion ||
		run.Assumptions.AsOf[:7] != u.Today[:7] || run.Assumptions.AsOf > u.Today {
		return daily.ErrConflict
	}
	if res := run.PlanResource; res != nil && !key.CommittedScenario {
		if res.Revision != u.approved {
			return daily.ErrConflict
		}
		if _, err := u.debtResourcePlan(ctx, res.PlanID); err != nil {
			return err
		}
	}
	for _, d := range run.Debts {
		if !slices.Contains(v.Sources, Source{Kind: "DEBT", Key: d.ID, Revision: d.Revision}) {
			return daily.ErrConflict
		}
	}
	for _, result := range run.Results {
		if result.Strategy != run.AcceptedStrategy || !result.Feasible {
			continue
		}
		v.source("DEBT_SCENARIO", id, 1)
		byDebt := make(map[string]int, len(v.Debts))
		for i, d := range v.Debts {
			byDebt[d.DebtID] = i
		}
		for _, month := range result.Months {
			i := slices.IndexFunc(v.Input.Months, func(m plancalc.MonthInput) bool { return m.Month == month.Month })
			if i >= 0 {
				v.Input.Months[i].DebtExtra = month.Extra
			}
			for _, payment := range month.Payments {
				j, ok := byDebt[payment.DebtID]
				if !ok {
					return daily.ErrConflict
				}
				if i >= 0 {
					v.Input.Debts[j].Periods[i].ScenarioExtra = payment.Extra
				}
				if payment.Balance.IsZero() && v.Debts[j].ScenarioPayoffMonth == "" {
					v.Debts[j].ScenarioPayoffMonth = month.Month
				}
			}
		}
		return nil
	}
	return daily.ErrConflict
}
