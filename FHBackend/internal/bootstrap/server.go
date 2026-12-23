package bootstrap

import (
	"context"
	"crypto/tls"
	"errors"
	"log/slog"
	"net"
	"net/http"
	"time"

	healthdb "FinanceHelperBackend/internal/health/infrastructure/postgres"
	"FinanceHelperBackend/internal/intelligence/infrastructure/mlhttp"
	"FinanceHelperBackend/internal/platform/config"
	"FinanceHelperBackend/internal/platform/observability"
	"FinanceHelperBackend/internal/platform/postgres"
)

func Run(ctx context.Context, cfg config.API, logger *slog.Logger) error {
	startup, cancel := context.WithTimeout(ctx, cfg.DatabaseTimeout)
	monitor := observability.New()
	pool, err := postgres.OpenAPI(startup, cfg.DatabaseURL, monitor)
	cancel()
	if err != nil {
		return err
	}
	defer pool.Close()
	auth, mailbox, err := newIdentity(pool, cfg.Identity, logger)
	if err != nil {
		return err
	}
	quality := newForecastMonitor()
	monitor.Registry.MustRegister(mailbox.failures, quality)
	var cert tls.Certificate
	if cfg.TLSCertFile != "" {
		cert, err = tls.LoadX509KeyPair(cfg.TLSCertFile, cfg.TLSKeyFile)
		if err != nil {
			return errors.New("cannot load HTTP TLS certificate and key")
		}
	}
	service := NewPlans(pool)
	if cfg.MLShadowVersion != "" {
		service = plansWithShadow(pool, cfg.MLShadowVersion)
	} else if cfg.MLURL != "" {
		client, err := mlhttp.New(cfg.MLURL, cfg.MLTokenFile)
		if err != nil {
			return err
		}
		service = plansWithForecast(pool, client)
	}
	api := newFinancialAPIWithLimit(pool, cfg.ImportsPerMinute, cfg.DebtReminderDays, service)
	server := &http.Server{
		Addr:              cfg.HTTPAddr,
		Handler:           newHandler(logger, healthdb.NewProbe(pool), auth, api, monitor),
		ReadHeaderTimeout: cfg.ReadHeaderTimeout,
		ReadTimeout:       uploadBudget + cfg.ReadHeaderTimeout,
		WriteTimeout:      uploadBudget + responseGrace,
		IdleTimeout:       60 * time.Second,
	}
	var lc net.ListenConfig
	ln, err := lc.Listen(ctx, "tcp", server.Addr)
	if err != nil {
		return err
	}
	if cfg.TLSCertFile != "" {
		ln = tls.NewListener(ln, &tls.Config{MinVersion: tls.VersionTLS12, Certificates: []tls.Certificate{cert}})
	}
	defer func() { _ = ln.Close() }()
	return monitor.Run(ctx, cfg.MetricsAddr, pool, nil, func(ctx context.Context) error {
		jobs, cancelJobs := context.WithCancel(ctx)
		done := make(chan struct{})
		go func() { defer close(done); runOutlooks(jobs, pool, api.plans, logger, quality) }()
		defer func() { cancelJobs(); <-done }()
		mailbox.start(ctx)
		defer mailbox.stop(cfg.ShutdownTimeout)
		logger.Info("api_listening", "address", ln.Addr().String())
		return serve(ctx, server, ln, cfg.ShutdownTimeout)
	})
}

func serve(ctx context.Context, server *http.Server, ln net.Listener, timeout time.Duration) error {
	done := make(chan error, 1)
	go func() { done <- server.Serve(ln) }()
	select {
	case err := <-done:
		return err
	case <-ctx.Done():
		shutdown, cancel := context.WithTimeout(context.WithoutCancel(ctx), timeout)
		defer cancel()
		err := server.Shutdown(shutdown)
		if err != nil {
			_ = server.Close()
		}
		serveErr := <-done
		if !errors.Is(serveErr, http.ErrServerClosed) {
			return errors.Join(err, serveErr)
		}
		return err
	}
}
