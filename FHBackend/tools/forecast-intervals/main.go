package main

import (
	"slices"

	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
	"FinanceHelperBackend/tools/internal/forecastcli"
)

type entry struct {
	Method string `json:"method"`
	Point  *int64 `json:"point"`
	Before bool   `json:"before"`
	Lo     *int64 `json:"lo"`
	Hi     *int64 `json:"hi"`
}

func collect(out plans.Outlook, months []string, simulated bool) [2]entry {
	var rows [2]entry
	for i, m := range out.Months {
		if m.ExpenseSource == "INSUFFICIENT" {
			continue
		}
		method := "model"
		if simulated {
			method = "fallback"
		} else if slices.Contains(months, m.Month) {
			method = "go"
		} else if out.Method == "history-3m.v1" {
			method = "reserve"
		}
		rows[i] = entry{Method: method, Point: new(m.Expenses.Kopecks()), Before: m.ExpenseInterval != nil}
	}
	plans.AddLocalIntervals(out, months)
	for i, m := range out.Months {
		if b := m.ExpenseInterval; b != nil {
			rows[i].Lo, rows[i].Hi = new(b.Lower.Kopecks()), new(b.Upper.Kopecks())
		}
	}
	return rows
}

func evaluate(s forecastcli.Snapshot) ([2][2]entry, error) {
	var rows [2][2]entry
	data := plancalc.Input{AsOf: s.Date, Months: s.Months}
	comparison, err := plans.ReplaySelection(
		data,
		s.Flows,
		s.History,
		s.Forecasts,
	)
	if err != nil {
		return rows, err
	}
	fallback, err := plans.ReplayOutlook(data, s.Flows, nil)
	if err != nil {
		return rows, err
	}
	rows[0] = collect(comparison.Selected, comparison.LocalMonths, false)
	rows[1] = collect(fallback, []string{}, true)
	return rows, nil
}

func main() {
	forecastcli.Main(evaluate)
}
