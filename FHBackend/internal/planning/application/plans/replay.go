package plans

import (
	"slices"
	"time"

	"FinanceHelperBackend/internal/intelligence/forecast"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

func ReplayOutlook(data plancalc.Input, flows []Flow, predictions []forecast.Estimate) (Outlook, error) {
	at, err := time.Parse(time.DateOnly, data.AsOf)
	if err != nil || len(data.Months) != 2 {
		return Outlook{}, plancalc.ErrInvalid
	}
	start := at.AddDate(0, 0, 1-at.Day())
	for i, m := range data.Months {
		if m.Month != start.AddDate(0, i, 0).Format(monthFormat) {
			return Outlook{}, plancalc.ErrInvalid
		}
	}
	if len(predictions) > 0 {
		periods := forecast.Periods(at)
		if !slices.EqualFunc(predictions, periods, func(p forecast.Estimate, q forecast.Period) bool {
			return p.Period == q && p.Prediction != nil && p.Interval.Lower != nil && p.Interval.Upper != nil &&
				p.Interval.Lower.Kopecks() >= 0 && p.Interval.Coverage == 0.9
		}) {
			return Outlook{}, forecast.ErrResponse
		}
	}
	return calculateOutlook(data, flows, at, predictions)
}
