package plans

import (
	"errors"
	"time"

	"FinanceHelperBackend/internal/intelligence/forecast"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

func sparsePurchases(asOf string, history []forecast.Day) bool {
	end, err := time.Parse(time.DateOnly, asOf)
	if err != nil {
		return false
	}
	current := end.AddDate(0, 0, 1-end.Day())
	first := current.AddDate(0, -3, 0)
	n := int(end.Sub(first) / (24 * time.Hour))
	if len(history) < n {
		return false
	}
	const monthlyDays = 6
	var prior, recent, activeMonths int
	var last time.Month
	for i, day := range history[len(history)-n:] {
		date := first.AddDate(0, 0, i)
		if !day.Observed || day.Date != date.Format(time.DateOnly) {
			return false
		}
		if day.Count <= 0 {
			continue
		}
		if date.Before(current) {
			prior++
			if date.Month() != last {
				activeMonths++
				last = date.Month()
			}
		} else {
			recent++
		}
		if prior > 3*monthlyDays || recent > monthlyDays {
			return false
		}
	}
	return activeMonths >= 2
}

func preferLocal(model, local Estimate) bool {
	amount := local.Expenses.Kopecks()
	if local.ExpenseSource != "HISTORY" || amount <= 0 {
		return false
	}
	return model.Expenses.Kopecks()-amount > amount/4
}

func selectSparse(
	data plancalc.Input,
	flows []Flow,
	model Outlook,
	offers []forecast.Estimate,
) (Outlook, []string) {
	local, err := makeOutlook(data, flows, model.GeneratedAt)
	if err != nil {
		return model, nil
	}
	keep := make([]forecast.Estimate, 0, len(offers))
	selected := make([]string, 0, len(offers))
	for j, p := range offers {
		i := len(model.Months) - len(offers) + j
		if preferLocal(model.Months[i], local.Months[i]) {
			selected = append(selected, local.Months[i].Month)
			continue
		}
		keep = append(keep, p)
	}
	switch len(keep) {
	case len(offers):
		return model, nil
	case 0:
		return local, selected
	}
	mixed, err := calculateOutlook(data, flows, model.GeneratedAt, keep)
	if err != nil {
		return model, nil
	}
	return mixed, selected
}

type ExpenseComparison struct {
	Original, Selected Outlook
	LocalMonths        []string
}

func ReplaySelection(
	data plancalc.Input,
	flows []Flow,
	history []forecast.Day,
	offers []forecast.Estimate,
) (ExpenseComparison, error) {
	before, err := ReplayOutlook(data, flows, offers)
	if errors.Is(err, forecast.ErrResponse) {
		before, err = ReplayOutlook(data, flows, nil)
	}
	if err != nil {
		return ExpenseComparison{}, err
	}
	result := ExpenseComparison{Original: before, Selected: before}
	if before.Method == monthlyMethod && sparsePurchases(data.AsOf, history) {
		result.Selected, result.LocalMonths = selectSparse(data, flows, before, offers)
	}
	return result, nil
}
