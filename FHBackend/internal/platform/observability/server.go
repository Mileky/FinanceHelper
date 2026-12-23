package observability

import (
	"context"
	"errors"
	"net"
	"net/http"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promhttp"
	"golang.org/x/sync/errgroup"

	healthdb "FinanceHelperBackend/internal/health/infrastructure/postgres"
)

type readiness func(context.Context) bool

func (m *Monitor) handler(ready readiness) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /health/live", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusOK) })
	mux.HandleFunc("GET /health/ready", func(w http.ResponseWriter, r *http.Request) {
		if !ready(r.Context()) {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		w.WriteHeader(http.StatusOK)
	})
	mux.Handle("GET /metrics", promhttp.HandlerFor(m.Registry, promhttp.HandlerOpts{MaxRequestsInFlight: 2, Timeout: 4 * time.Second}))
	return mux
}

func (m *Monitor) Run(ctx context.Context, addr string, pool *pgxpool.Pool, connected func() bool, work func(context.Context) error) error {
	if addr == "" {
		return work(ctx)
	}
	ln, err := (&net.ListenConfig{}).Listen(ctx, "tcp", addr)
	if err != nil {
		return errors.New("cannot listen on METRICS_ADDR")
	}
	probe := healthdb.NewProbe(pool)
	ready := func(ctx context.Context) bool {
		check, cancel := context.WithTimeout(ctx, 2*time.Second)
		defer cancel()
		return (connected == nil || connected()) && probe.Ping(check) == nil && check.Err() == nil
	}
	m.registerPool(pool)
	m.Registry.MustRegister(prometheus.NewGaugeFunc(prometheus.GaugeOpts{Name: "finance_ready", Help: "All required process dependencies are ready."}, func() float64 {
		if ready(ctx) {
			return 1
		}
		return 0
	}))
	srv := &http.Server{Handler: m.handler(ready), ReadHeaderTimeout: 2 * time.Second, ReadTimeout: 4 * time.Second, WriteTimeout: 6 * time.Second, IdleTimeout: 30 * time.Second}
	group, child := errgroup.WithContext(ctx)
	group.Go(func() error {
		if err := srv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
			return errors.New("diagnostics listener failed")
		}
		return nil
	})
	group.Go(func() error {
		defer func() { _ = srv.Close() }()
		return work(child)
	})
	return group.Wait()
}
