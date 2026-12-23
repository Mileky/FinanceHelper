package plans

import (
	"slices"

	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

func comparePayoffs(left, right Version) []DebtPayoff {
	a, b := payoffs(left), payoffs(right)
	ids := make([]string, 0, len(a)+len(b))
	for id := range a {
		ids = append(ids, id)
	}
	for id := range b {
		if _, ok := a[id]; !ok {
			ids = append(ids, id)
		}
	}
	slices.Sort(ids)
	out := make([]DebtPayoff, 0, len(ids))
	lookup := func(estimates map[string]PayoffEstimate, id string) PayoffEstimate {
		if v, ok := estimates[id]; ok {
			return v
		}
		return PayoffEstimate{UnavailableReason: "NOT_IN_PLAN"}
	}
	for _, id := range ids {
		out = append(out, DebtPayoff{DebtID: id, Left: lookup(a, id), Right: lookup(b, id)})
	}
	return out
}

func payoffs(v Version) map[string]PayoffEstimate {
	out := make(map[string]PayoffEstimate, len(v.Snapshot.Debts))
	for _, d := range v.Snapshot.Debts {
		out[d.DebtID] = PayoffEstimate{UnavailableReason: "NO_PAYMENT_DETAILS"}
	}
	for i, d := range v.Snapshot.Input.Debts {
		out[d.DebtID] = estimatePayoff(v, i, d)
	}
	return out
}

func estimatePayoff(v Version, index int, d plancalc.DebtBasis) PayoffEstimate {
	missing := func(reason string) PayoffEstimate { return PayoffEstimate{UnavailableReason: reason} }
	if len(v.Result.Months) == 0 || len(v.Result.Months) != len(d.Periods) {
		return missing("NO_PAYMENT_DETAILS")
	}
	month := ""
	for i, m := range v.Result.Months {
		if index >= len(m.DebtPayments) || m.DebtPayments[index].DebtID != d.DebtID {
			return missing("NO_PAYMENT_DETAILS")
		}
		p := m.DebtPayments[index]
		period := d.Periods[i]
		if period.UnknownAllocation || v.CalculatorVersion == "3" && slices.Contains(m.Warnings, "UNKNOWN_DEBT_ALLOCATION") && p.Minimum.IsPositive() {
			return missing("UNKNOWN_ALLOCATION")
		}
		if month == "" && period.Unscheduled && period.Minimum == nil && !d.Balance.IsZero() {
			return missing("UNKNOWN_MINIMUM")
		}
		if !p.Balance.IsZero() {
			continue
		}
		if month == "" || p.Minimum.IsPositive() || p.Extra.IsPositive() {
			month = m.Month
		}
	}
	if month == "" {
		return missing("BEYOND_HORIZON")
	}
	if d.Balance.IsZero() && month == v.Result.Months[0].Month && v.Result.Months[0].DebtPayments[index].Minimum.IsZero() {
		return missing("NO_BALANCE")
	}
	return PayoffEstimate{Month: month}
}
