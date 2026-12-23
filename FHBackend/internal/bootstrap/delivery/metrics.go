package delivery

import (
	"context"
	"sync/atomic"
	"time"

	"github.com/prometheus/client_golang/prometheus"

	"FinanceHelperBackend/internal/async"
	"FinanceHelperBackend/internal/async/diagnostics"
	"FinanceHelperBackend/internal/async/rabbitmq"
)

type deliveryMetrics struct {
	store                                 *diagnostics.Service
	connected                             atomic.Int32
	expected                              int32
	active                                *prometheus.GaugeVec
	elapsed                               *prometheus.HistogramVec
	sampled, broker, pending, lag, failed prometheus.Gauge
	waiting, oldest, depth, dead, jobs    *prometheus.GaugeVec
}

func newDeliveryMetrics(reg *prometheus.Registry, store *diagnostics.Service, process string) *deliveryMetrics {
	gauge := func(name, help string) prometheus.Gauge {
		g := prometheus.NewGauge(prometheus.GaugeOpts{Name: "finance_" + name, Help: help})
		reg.MustRegister(g)
		return g
	}
	vector := func(name, help string, labels ...string) *prometheus.GaugeVec {
		g := prometheus.NewGaugeVec(prometheus.GaugeOpts{Name: "finance_" + name, Help: help}, labels)
		reg.MustRegister(g)
		return g
	}
	m := &deliveryMetrics{store: store,
		active:  vector("worker_active", "Deliveries being handled.", "queue"),
		elapsed: prometheus.NewHistogramVec(prometheus.HistogramOpts{Name: "finance_delivery_duration_seconds", Help: "Observed delivery outcomes and elapsed time.", Buckets: []float64{.005, .01, .025, .05, .1, .25, .5, 1, 2.5, 5, 10, 30, 60}}, []string{"component", "outcome"}),
	}
	reg.MustRegister(m.elapsed)
	if process == "worker" {
		for _, name := range async.Queues() {
			if async.ActiveQueue(name) {
				m.expected++
				m.active.WithLabelValues(name)
			}
		}
		return m
	}
	m.expected = 1
	m.sampled = gauge("delivery_snapshot_timestamp_seconds", "Last successful PostgreSQL diagnostics snapshot.")
	m.broker = gauge("broker_available", "All RabbitMQ queue depths were available at the last attempt.")
	m.pending = gauge("outbox_pending", "Events awaiting publication.")
	m.lag = gauge("outbox_lag_seconds", "Oldest pending event age.")
	m.failed = gauge("outbox_failed", "Exhausted Outbox events.")
	m.waiting = vector("worker_waiting", "Published events awaiting their consumer effect.", "queue")
	m.oldest = vector("worker_lag_seconds", "Age of oldest event awaiting its consumer effect.", "queue")
	m.depth = vector("queue_depth", "Messages ready on the broker.", "queue")
	m.dead = vector("dlq_messages", "Dead-letter queue depth.", "queue")
	m.jobs = vector("job_rows", "Current import rows, local push attempts, hourly jobs, daily runs and daily months by state.", "job", "state")
	return m
}

func (m *deliveryMetrics) ready() bool { return m.connected.Load() == m.expected }

func (m *deliveryMetrics) Observe(ctx context.Context, component, outcome string, elapsed time.Duration) error {
	m.elapsed.WithLabelValues(component, outcome).Observe(elapsed.Seconds())
	return m.store.Observe(ctx, component, outcome, elapsed)
}

func (m *deliveryMetrics) sample(ctx context.Context, url string) {
	ticker := time.NewTicker(30 * time.Second)
	defer ticker.Stop()
	var client *rabbitmq.Client
	defer func() {
		if client != nil {
			_ = client.Close()
		}
	}()
	for ctx.Err() == nil {
		check, cancel := context.WithTimeout(ctx, 10*time.Second)
		var inspector diagnostics.Inspector
		if client == nil && m.ready() {
			client, _ = rabbitmq.Open(check, url)
		}
		if client != nil {
			inspector = client
		}
		report, err := m.store.Status(check, inspector)
		jobs, jobErr := m.store.JobStates(check)
		cancel()
		if err == nil && jobErr == nil {
			m.update(report, jobs)
		}
		if !report.BrokerAvailable && client != nil {
			_ = client.Close()
			client = nil
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

func (m *deliveryMetrics) update(r diagnostics.Report, states []diagnostics.JobState) {
	m.pending.Set(float64(r.Pending))
	m.lag.Set(float64(r.OldestSeconds))
	m.failed.Set(float64(r.Failed))
	if r.BrokerAvailable {
		m.broker.Set(1)
	} else {
		m.broker.Set(0)
		m.depth.Reset()
		m.dead.Reset()
	}
	for _, name := range async.Queues() {
		q := r.Queues[name]
		if async.ActiveQueue(name) {
			m.waiting.WithLabelValues(name).Set(float64(q.Waiting))
			m.oldest.WithLabelValues(name).Set(float64(q.OldestSeconds))
		}
		if r.BrokerAvailable && q.Ready != nil && q.DLQ != nil {
			m.depth.WithLabelValues(name).Set(float64(*q.Ready))
			m.dead.WithLabelValues(name).Set(float64(*q.DLQ))
		}
	}
	m.jobs.Reset()
	for _, state := range states {
		m.jobs.WithLabelValues(state.Job, state.State).Set(float64(state.Total))
	}
	m.sampled.SetToCurrentTime()
}
