package debts

import "FinanceHelperBackend/internal/debts/domain/debtcalc"

func (d Debt) PlanningItems(day string) ([]Item, error) {
	v, err := d.progress(d.latest(), day)
	if err != nil {
		return nil, err
	}
	for i := range v.Items {
		row := &v.Items[i]
		row.Split = d.remainingSplit(*row)
	}
	return v.Items, nil
}

func (d Debt) PlanningTerms(day string) debtcalc.Terms {
	for i := len(d.Versions) - 1; i >= 0; i-- {
		if d.Versions[i].EffectiveFrom <= day {
			return d.Versions[i].Terms
		}
	}
	return debtcalc.Terms{}
}

func (d Debt) PlanningPricing(asOf, through string, rows []Item) (*debtcalc.Terms, *debtcalc.Accrual, error) {
	for len(d.Versions) > 0 && d.latest().EffectiveFrom > through {
		d.Versions = d.Versions[:len(d.Versions)-1]
	}
	if d.LedgerBalance.IsZero() || len(d.Versions) == 0 {
		return nil, nil, nil
	}
	t, err := d.scenarioTerms(asOf)
	if err != nil || t.AnnualRate == nil && len(t.RateChanges) == 0 {
		return nil, nil, err
	}
	carry, err := d.openInterest(asOf, d.LedgerBalance, rows)
	if err != nil {
		return nil, nil, err
	}
	t.FirstDueDate, t.DueDates, t.Periods, t.MinimumPayment = "", nil, 0, nil
	return &t, &carry, nil
}

func (d Debt) RedirectSnapshot(day string) debtcalc.DebtSnapshot {
	row := debtcalc.DebtSnapshot{ID: d.ID, Kind: d.Kind, Balance: d.LedgerBalance, Terms: d.PlanningTerms(day)}
	if c, remaining, status := d.statementProgress(day); c != nil && status == "PENDING" {
		row.GraceAmount = &remaining
		row.GraceUntil = c.GraceUntil
	}
	return row
}
