package plans

import (
	"slices"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
)

var localRadii = [2][8]int64{
	{2831, 4157, 2606, 3399, 10000, 10000, 9023, 10000},
	{5854, 3982, 944, 6227, 10673, 9362, 944, 11503},
}

func AddLocalIntervals(run Outlook, localMonths []string) {
	if len(run.History) != 3 || len(run.Months) != 2 {
		return
	}
	at, err := time.Parse(time.DateOnly, run.AsOf)
	if err != nil {
		return
	}
	var total, high int64
	low := run.History[0].Expenses.Kopecks()
	var active int
	for _, m := range run.History {
		v := m.Expenses.Kopecks()
		if v > 0 {
			active++
		}
		total += v
		high = max(high, v)
		low = min(low, v)
	}
	if active < 2 || total <= 0 {
		return
	}
	scale := (total + 1) / 3
	offset := 0
	if 2*(high-low) > scale {
		offset = 4
	}
	lastDay := at.AddDate(0, 0, 1).Month() != at.Month()
	for i := range run.Months {
		m := &run.Months[i]
		if m.ExpenseSource != "HISTORY" || m.ExpenseInterval != nil {
			continue
		}
		if i == 0 && lastDay {
			continue
		}
		selected := slices.Contains(localMonths, m.Month)
		if run.Method != outlookMethod && !selected {
			continue
		}
		bucket := 3
		if i == 0 {
			bucket = min(2, (at.Day()-1)/10)
		}
		group := 0
		if selected {
			group = 1
		}
		m.ExpenseInterval = localInterval(*m, scale, localRadii[group][offset+bucket])
	}
}

func localInterval(m Estimate, scale, bp int64) *ExpenseInterval {
	radius := scale/10000*bp + (scale%10000*bp+9999)/10000
	floor := m.ActualExpenses.Kopecks() + m.Charges.Kopecks()
	for _, c := range m.Categories {
		floor += c.Scheduled.Kopecks()
	}
	point := m.Expenses.Kopecks()
	lower, err := money.FromKopecks(max(floor, point-radius))
	if err != nil || lower.Compare(m.Expenses) > 0 {
		return nil
	}
	upper, err := money.FromKopecks(point + radius)
	if err != nil || lower.Compare(upper) >= 0 {
		return nil
	}
	return &ExpenseInterval{Lower: lower, Upper: upper}
}
