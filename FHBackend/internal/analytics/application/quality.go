package analytics

import (
	"cmp"
	"math"
	"slices"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
)

type Observation struct {
	Month, Horizon, Method string
	Actual                 money.Money
	Estimate, Alternative  *money.Money
	Interval               *ExpenseInterval
}

type Quality struct {
	Month          string   `json:"month,omitempty"`
	Horizon        string   `json:"horizon"`
	Method         string   `json:"method"`
	Samples        int      `json:"samples"`
	Forecasts      int      `json:"forecasts"`
	MAE            *float64 `json:"mae_rub"`
	RMSE           *float64 `json:"rmse_rub"`
	WAPE           *float64 `json:"wape_percent"`
	Intervals      int      `json:"intervals"`
	Hits           int      `json:"hits"`
	Coverage       *float64 `json:"coverage_percent"`
	Width          *float64 `json:"mean_width_rub"`
	Pairs          int      `json:"pairs"`
	PairedMAE      *float64 `json:"paired_mae_rub"`
	PairedGoMAE    *float64 `json:"paired_go_mae_rub"`
	PairedModelMAE *float64 `json:"paired_model_mae_rub"`
}
type QualityReport struct {
	At     time.Time `json:"generated_at"`
	Totals []Quality `json:"last_12_closed_months"`
	Months []Quality `json:"by_month"`
}

type group struct{ month, horizon, method string }
type sums struct {
	Quality
	abs, square, volume, width, pair, goPair, modelPair float64
}
type QualityStats struct{ groups map[group]*sums }

func (s *QualityStats) Add(v Observation) {
	if s.groups == nil {
		s.groups = make(map[group]*sums)
	}
	for _, month := range []string{"", v.Month} {
		key := group{month, v.Horizon, v.Method}
		g := s.groups[key]
		if g == nil {
			g = &sums{Quality: Quality{Month: month, Horizon: v.Horizon, Method: v.Method}}
			s.groups[key] = g
		}
		g.Samples++
		if v.Estimate == nil {
			continue
		}
		g.Forecasts++
		diff := math.Abs(float64(v.Estimate.Kopecks() - v.Actual.Kopecks()))
		g.abs += diff
		g.square += diff * diff
		g.volume += math.Abs(float64(v.Actual.Kopecks()))
		if b := v.Interval; b != nil && b.Lower.Compare(b.Upper) < 0 && b.Lower.Compare(*v.Estimate) <= 0 && b.Upper.Compare(*v.Estimate) >= 0 {
			g.Intervals++
			g.width += float64(b.Upper.Kopecks() - b.Lower.Kopecks())
			if v.Actual.Compare(b.Lower) >= 0 && v.Actual.Compare(b.Upper) <= 0 {
				g.Hits++
			}
		}
		if v.Alternative != nil {
			g.Pairs++
			g.pair += diff
			alternative := math.Abs(float64(v.Alternative.Kopecks() - v.Actual.Kopecks()))
			if v.Method == "selected_local" {
				g.goPair += diff
				g.modelPair += alternative
			} else {
				g.goPair += alternative
				g.modelPair += diff
			}
		}
	}
}

func (s QualityStats) Report(at time.Time) QualityReport {
	r := QualityReport{At: at.UTC(), Totals: []Quality{}, Months: []Quality{}}
	for _, g := range s.groups {
		row := g.Quality
		if n := float64(g.Forecasts); n > 0 {
			row.MAE = new(g.abs / n / 100)
			row.RMSE = new(math.Sqrt(g.square/n) / 100)
		}
		if g.volume > 0 {
			row.WAPE = new(g.abs * 100 / g.volume)
		}
		if n := float64(g.Intervals); n > 0 {
			row.Coverage = new(100 * float64(g.Hits) / n)
			row.Width = new(g.width / n / 100)
		}
		if n := float64(g.Pairs); n > 0 {
			row.PairedMAE = new(g.pair / n / 100)
			row.PairedGoMAE = new(g.goPair / n / 100)
			row.PairedModelMAE = new(g.modelPair / n / 100)
		}
		if row.Month == "" {
			r.Totals = append(r.Totals, row)
		} else {
			r.Months = append(r.Months, row)
		}
	}
	for _, rows := range [][]Quality{r.Totals, r.Months} {
		slices.SortFunc(rows, func(a, b Quality) int {
			return cmp.Or(cmp.Compare(a.Month, b.Month), cmp.Compare(a.Horizon, b.Horizon), cmp.Compare(a.Method, b.Method))
		})
	}
	return r
}
