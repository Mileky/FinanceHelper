package main

import (
	"slices"

	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
	"FinanceHelperBackend/tools/internal/forecastcli"
)

type estimate struct {
	Amount *int64 `json:"amount"`
	Lower  *int64 `json:"lower"`
	Upper  *int64 `json:"upper"`
}

func values(m plans.Estimate) estimate {
	if m.ExpenseSource == "INSUFFICIENT" {
		return estimate{}
	}
	out := estimate{Amount: new(m.Expenses.Kopecks())}
	if b := m.ExpenseInterval; b != nil {
		out.Lower, out.Upper = new(b.Lower.Kopecks()), new(b.Upper.Kopecks())
	}
	return out
}

type result struct {
	Previous estimate `json:"previous"`
	Selected estimate `json:"selected"`
	Switched bool     `json:"switched"`
}

func evaluate(s forecastcli.Snapshot) ([2]result, error) {
	var rows [2]result
	c, err := plans.ReplaySelection(
		plancalc.Input{AsOf: s.Date, Months: s.Months},
		s.Flows, s.History, s.Forecasts,
	)
	if err != nil {
		return rows, err
	}
	for i, m := range c.Selected.Months {
		rows[i] = result{
			Previous: values(c.Original.Months[i]),
			Selected: values(m),
			Switched: slices.Contains(c.LocalMonths, m.Month),
		}
	}
	return rows, nil
}

func main() {
	forecastcli.Main(evaluate)
}
