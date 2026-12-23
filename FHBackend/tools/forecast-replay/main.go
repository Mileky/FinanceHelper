package main

import (
	"errors"

	"FinanceHelperBackend/internal/intelligence/forecast"
	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
	"FinanceHelperBackend/tools/internal/forecastcli"
)

type snapshot struct {
	Date        string                `json:"as_of"`
	Months      []plancalc.MonthInput `json:"months"`
	Flows       []plans.Flow          `json:"flows"`
	Predictions []forecast.Estimate   `json:"forecasts"`
}

type result struct {
	Go    *int64 `json:"go"`
	Model *int64 `json:"model"`
	Lower *int64 `json:"lower"`
	Upper *int64 `json:"upper"`
}

func evaluate(in snapshot) ([2]result, error) {
	var out [2]result
	data := plancalc.Input{AsOf: in.Date, Months: in.Months}
	base, err := plans.ReplayOutlook(data, in.Flows, nil)
	if err != nil {
		return out, err
	}
	for i, m := range base.Months {
		if m.ExpenseSource != "INSUFFICIENT" {
			v := m.Expenses.Kopecks()
			out[i].Go = &v
		}
	}
	if len(in.Predictions) == 0 {
		return out, nil
	}
	run, err := plans.ReplayOutlook(data, in.Flows, in.Predictions)
	if errors.Is(err, forecast.ErrResponse) {
		return out, nil
	}
	if err != nil {
		return out, err
	}
	for i, m := range run.Months {
		if i == 0 && len(in.Predictions) == 1 {
			continue
		}
		v := m.Expenses.Kopecks()
		out[i].Model = &v
		if b := m.ExpenseInterval; b != nil {
			lo, hi := b.Lower.Kopecks(), b.Upper.Kopecks()
			out[i].Lower, out[i].Upper = &lo, &hi
		}
	}
	return out, nil
}

func main() {
	forecastcli.Main(evaluate)
}
