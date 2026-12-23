package observability

import (
	"context"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/collectors"
)

type Monitor struct {
	Registry     *prometheus.Registry
	http         *prometheus.HistogramVec
	queries      *prometheus.HistogramVec
	transactions *prometheus.HistogramVec
	commits      *prometheus.CounterVec
}

func New() *Monitor {
	m := &Monitor{
		Registry: prometheus.NewRegistry(),
		http: prometheus.NewHistogramVec(prometheus.HistogramOpts{
			Name: "finance_http_request_duration_seconds", Help: "Time to complete an API request.",
			Buckets: []float64{.005, .01, .025, .05, .1, .2, .3, .5, .75, 1, 1.5, 2, 3, 5, 10, 30},
		}, []string{"method", "route", "status"}),
		queries:      prometheus.NewHistogramVec(prometheus.HistogramOpts{Name: "finance_db_query_duration_seconds", Help: "PostgreSQL query duration including result consumption."}, []string{"outcome"}),
		transactions: prometheus.NewHistogramVec(prometheus.HistogramOpts{Name: "finance_db_transaction_duration_seconds", Help: "PostgreSQL transactions from BEGIN to COMMIT or ROLLBACK."}, []string{"action", "outcome"}),
		commits:      prometheus.NewCounterVec(prometheus.CounterOpts{Name: "finance_ledger_commits_total", Help: "Commit attempts after a Ledger transaction insert. Errors include ambiguous outcomes."}, []string{"outcome"}),
	}
	m.Registry.MustRegister(collectors.NewProcessCollector(collectors.ProcessCollectorOpts{}), collectors.NewGoCollector(), m.http, m.queries, m.transactions, m.commits)
	for _, outcome := range []string{"ok", "error"} {
		m.commits.WithLabelValues(outcome)
	}
	return m
}

func (m *Monitor) ObserveHTTP(method, route string, status int, elapsed time.Duration) {
	m.http.WithLabelValues(method, route, strconv.Itoa(status)).Observe(elapsed.Seconds())
}

func (m *Monitor) registerPool(pool *pgxpool.Pool) {
	for name, f := range map[string]func(*pgxpool.Stat) int32{
		"acquired": (*pgxpool.Stat).AcquiredConns, "idle": (*pgxpool.Stat).IdleConns, "max": (*pgxpool.Stat).MaxConns,
	} {
		m.Registry.MustRegister(prometheus.NewGaugeFunc(prometheus.GaugeOpts{Name: "finance_db_pool_" + name, Help: "PostgreSQL connections (" + name + ")."}, func() float64 { return float64(f(pool.Stat())) }))
	}
	m.Registry.MustRegister(prometheus.NewCounterFunc(prometheus.CounterOpts{Name: "finance_db_pool_acquire_seconds_total", Help: "Cumulative time acquiring PostgreSQL connections."}, func() float64 { return pool.Stat().AcquireDuration().Seconds() }))
}

type queryKey struct{}
type query struct {
	start time.Time
	kind  string
}

const ledgerKey = "finance.ledger"
const txStart = "finance.txStart"

func (m *Monitor) TraceQueryStart(ctx context.Context, _ *pgx.Conn, data pgx.TraceQueryStartData) context.Context {
	q := query{start: time.Now()}
	switch {
	case strings.HasPrefix(data.SQL, "-- name: InsertLedgerTransaction :one"):
		q.kind = "ledger"
	case strings.HasPrefix(data.SQL, "begin"):
		q.kind = "begin"
	case data.SQL == "commit" || data.SQL == "rollback":
		q.kind = data.SQL
	}
	return context.WithValue(ctx, queryKey{}, q)
}

func (m *Monitor) TraceQueryEnd(ctx context.Context, c *pgx.Conn, data pgx.TraceQueryEndData) {
	q, ok := ctx.Value(queryKey{}).(query)
	if !ok {
		return
	}
	outcome := "ok"
	if data.Err != nil {
		outcome = "error"
	}
	m.queries.WithLabelValues(outcome).Observe(time.Since(q.start).Seconds())
	if q.kind != "" {
		m.boundary(c.PgConn().CustomData(), q.kind, outcome, data.CommandTag.String())
	}
}

func (m *Monitor) boundary(state map[string]any, kind, outcome, tag string) {
	switch kind {
	case "ledger":
		if outcome == "ok" {
			state[ledgerKey] = true
		}
	case "begin":
		delete(state, ledgerKey)
		if outcome == "ok" {
			state[txStart] = time.Now()
		}
	case "rollback", "commit":
		if kind == "commit" && tag != "COMMIT" {
			outcome = "error"
		}
		if start, ok := state[txStart].(time.Time); ok {
			m.transactions.WithLabelValues(kind, outcome).Observe(time.Since(start).Seconds())
			delete(state, txStart)
		}
		if kind == "commit" && state[ledgerKey] == true {
			m.commits.WithLabelValues(outcome).Inc()
		}
		delete(state, ledgerKey)
	}
}
