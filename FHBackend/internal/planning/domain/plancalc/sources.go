package plancalc

import "FinanceHelperBackend/internal/finance/domain/money"

func flowSource(scheduled money.Money, estimate, override *money.Money, forecast string, floor bool, final money.Money) AmountSource {
	src := AmountSource{Source: "NONE"}
	if scheduled.IsPositive() {
		src.Source = "SCHEDULE"
		src.Scheduled = &scheduled
	}
	requested := scheduled
	switch {
	case override != nil:
		requested = *override
		if !floor || requested.Compare(scheduled) >= 0 {
			src.Source = "MANUAL"
		}
	case estimate != nil && (scheduled.IsZero() || estimate.Compare(scheduled) > 0):
		requested = *estimate
		src.Source = forecast
		if forecast != "HISTORY_3M" && forecast != "ML" {
			src.Source = "PLAN"
		}
	}
	if requested != final {
		src.Requested = &requested
	}
	return src
}

func (m *projectionMonth) describeSources(src MonthInput, first bool) {
	var income, essential, optional, fixedDebt, fixedCharges money.Money
	for _, e := range m.events {
		switch e.Kind {
		case Income:
			income, _ = income.Add(e.Amount)
		case Essential:
			essential, _ = essential.Add(e.Amount)
		case Discretionary:
			optional, _ = optional.Add(e.Amount)
		case Debt:
			if e.Source != "DEBT_ESTIMATED_MINIMUM" && e.Source != "DEBT_CALCULATED" {
				fixedDebt, _ = fixedDebt.Add(e.Amount)
				fixedCharges, _ = fixedCharges.Add(e.Charges)
			}
		}
	}
	o := m.override
	out := map[string]AmountSource{
		"opening":       {Source: "CALCULATED"},
		"income":        flowSource(income, src.IncomeEstimate, o.Income, m.ForecastSource, false, m.Income),
		"essential":     flowSource(essential, src.EssentialEstimate, o.Essential, m.ForecastSource, true, m.Essential),
		"discretionary": flowSource(optional, src.DiscretionaryEstimate, o.Discretionary, m.ForecastSource, false, m.Discretionary),
		"goal_total":    {Source: "PLAN"},
		"reserve":       {Source: "PLAN"},
		"debt_extra":    {Source: "PLAN"},
		"min_free":      {Source: "PLAN"},
		"charges":       {Source: "CALCULATED"},
		"debt_minimum":  {Source: "PLAN"},
	}
	if first {
		out["opening"] = AmountSource{Source: "FACT"}
	}
	if fixedDebt.IsPositive() {
		source := "SCHEDULE"
		if fixedDebt != m.DebtMinimum {
			source = "MIXED"
		}
		out["debt_minimum"] = AmountSource{Source: source, Scheduled: &fixedDebt}
	}
	if fixedCharges.IsPositive() {
		source := "SCHEDULE"
		if fixedCharges != m.Charges {
			source = "MIXED"
		}
		out["charges"] = AmountSource{Source: source, Scheduled: &fixedCharges}
	}
	if o.MinFree != nil || m.MinFree.IsPositive() {
		out["min_free"] = AmountSource{Source: "MANUAL"}
	}
	if o.Reserve != nil {
		out["reserve"] = allocatedSource("MANUAL", *o.Reserve, m.Reserve)
	}
	switch {
	case o.DebtExtra != nil:
		out["debt_extra"] = allocatedSource("MANUAL", *o.DebtExtra, m.DebtExtra)
	case src.DebtExtra.IsPositive():
		out["debt_extra"] = allocatedSource("DEBT_SCENARIO", src.DebtExtra, m.DebtExtra)
	}
	if len(m.contributions) > 0 {
		source := "MANUAL"
		if len(m.contributions) < len(m.Goals) {
			source = "MIXED"
		}
		out["goal_total"] = AmountSource{Source: source}
	}
	for _, key := range []string{"closing", "deficit", "timing_gap", "protected", "budget_excess", "minimum_opening"} {
		out[key] = AmountSource{Source: "CALCULATED"}
	}
	m.AmountSources = out
}

func allocatedSource(origin string, requested, actual money.Money) AmountSource {
	s := AmountSource{Source: origin}
	if requested != actual {
		s.Requested = &requested
	}
	return s
}
