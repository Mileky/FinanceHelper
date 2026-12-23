package bootstrap

import (
	"context"
	"log/slog"
	"sync/atomic"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/prometheus/client_golang/prometheus"

	"FinanceHelperBackend/internal/analytics/application"
	analyticsdb "FinanceHelperBackend/internal/analytics/infrastructure/postgres"
)

type forecastMonitor struct {
	latest                                                       atomic.Pointer[analytics.QualityReport]
	updated, samples, estimates, intervals, hits, wape, coverage *prometheus.Desc
}

func newForecastMonitor() *forecastMonitor {
	metric := func(name, help string) *prometheus.Desc {
		return prometheus.NewDesc("finance_forecast_"+name, help, []string{"horizon", "method"}, nil)
	}
	return &forecastMonitor{
		updated:   prometheus.NewDesc("finance_forecast_quality_timestamp_seconds", "Last successful refresh of closed-month forecast metrics.", nil, nil),
		samples:   metric("samples", "First snapshots per owner and horizon over 12 closed months."),
		estimates: metric("estimates", "Available estimates over 12 closed months."),
		intervals: metric("intervals", "Non-degenerate intervals evaluated over 12 closed months."),
		hits:      metric("interval_hits", "Evaluated intervals containing actual consumption."),
		wape:      metric("wape_ratio", "Sum of absolute errors divided by sum of absolute actuals."),
		coverage:  metric("coverage_ratio", "Share of evaluated intervals containing actual consumption."),
	}
}

func (m *forecastMonitor) Describe(ch chan<- *prometheus.Desc) {
	for _, d := range []*prometheus.Desc{m.updated, m.samples, m.estimates, m.intervals, m.hits, m.wape, m.coverage} {
		ch <- d
	}
}
func (m *forecastMonitor) Collect(ch chan<- prometheus.Metric) {
	r := m.latest.Load()
	if r == nil {
		return
	}
	ch <- prometheus.MustNewConstMetric(m.updated, prometheus.GaugeValue, float64(r.At.Unix()))
	for _, v := range r.Totals {
		send := func(d *prometheus.Desc, value float64) {
			ch <- prometheus.MustNewConstMetric(d, prometheus.GaugeValue, value, v.Horizon, v.Method)
		}
		send(m.samples, float64(v.Samples))
		send(m.estimates, float64(v.Forecasts))
		send(m.intervals, float64(v.Intervals))
		send(m.hits, float64(v.Hits))
		if v.WAPE != nil {
			send(m.wape, *v.WAPE/100)
		}
		if v.Coverage != nil {
			send(m.coverage, *v.Coverage/100)
		}
	}
}

func (m *forecastMonitor) refresh(ctx context.Context, pool *pgxpool.Pool, log *slog.Logger) {
	check, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	r, err := analyticsdb.ForecastQuality(check, pool, time.Now())
	if err == nil {
		m.latest.Store(&r)
	} else if ctx.Err() == nil {
		log.WarnContext(ctx, "forecast quality refresh failed")
	}
}
