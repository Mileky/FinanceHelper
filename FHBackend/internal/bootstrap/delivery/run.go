package delivery

import (
	"context"
	"io"
	"log/slog"
	"sync"
	"time"

	analyticsdb "FinanceHelperBackend/internal/analytics/infrastructure/postgres"
	"FinanceHelperBackend/internal/async"
	"FinanceHelperBackend/internal/async/diagnostics"
	asyncdb "FinanceHelperBackend/internal/async/postgres"
	"FinanceHelperBackend/internal/async/rabbitmq"
	"FinanceHelperBackend/internal/bootstrap/importjobs"
	"FinanceHelperBackend/internal/intelligence/forecast"
	"FinanceHelperBackend/internal/intelligence/infrastructure/forecastdb"
	"FinanceHelperBackend/internal/intelligence/infrastructure/mlhttp"
	"FinanceHelperBackend/internal/notifications"
	"FinanceHelperBackend/internal/platform/config"
	"FinanceHelperBackend/internal/platform/logging"
	"FinanceHelperBackend/internal/platform/observability"
	"FinanceHelperBackend/internal/platform/postgres"
)

func Run(ctx context.Context, process, version string, out io.Writer) error {
	cfg, err := config.LoadAsync(process)
	if err != nil {
		return err
	}
	startup, cancel := context.WithTimeout(ctx, cfg.StartupTimeout)
	monitor := observability.New()
	pool, err := postgres.OpenTraced(startup, cfg.DatabaseURL, monitor)
	cancel()
	if err != nil {
		return err
	}
	defer pool.Close()
	log := logging.NewProcess(out, "finance-"+process, cfg.Environment, version, cfg.LogFormat, cfg.LogLevel)
	metrics := newDeliveryMetrics(monitor.Registry, diagnostics.New(pool), process)
	engine := async.Engine{Store: asyncdb.New(pool), Metrics: metrics, Log: log,
		Lease: cfg.Lease, PublishTimeout: cfg.PublishTimeout, MaxAttempts: cfg.MaxAttempts}
	return monitor.Run(ctx, cfg.MetricsAddr, pool, metrics.ready, func(ctx context.Context) error {
		if process == "outbox" {
			if cfg.MetricsAddr != "" {
				var group sync.WaitGroup
				group.Go(func() { metrics.sample(ctx, cfg.AMQPURL) })
				defer group.Wait()
			}
			serve(ctx, cfg, engine, "outbox", metrics)
		} else {
			var predictor forecast.ExpenseForecaster
			if cfg.MLURL != "" {
				client, err := mlhttp.New(cfg.MLURL, cfg.MLTokenFile)
				if err != nil {
					log.WarnContext(ctx, "ML forecast configuration unavailable")
				} else {
					predictor = client
				}
			}
			jobs := forecastdb.New(pool, predictor)
			engine.Store = asyncdb.NewWorker(pool, importjobs.New(pool, nil, 0).Process, notifications.NewWithLeadDays(pool, cfg.DebtReminderDays), jobs.Process)
			var group sync.WaitGroup
			group.Go(func() { notifications.RunLocalPush(ctx, pool, log) })
			group.Go(func() { recoverAnalytics(ctx, analyticsdb.New(pool).RecoverExpired, log) })
			for _, queue := range async.Queues() {
				if !async.ActiveQueue(queue) {
					continue
				}
				group.Go(func() { serve(ctx, cfg, engine, queue, metrics) })
			}
			group.Wait()
		}
		return nil
	})
}

func recoverAnalytics(ctx context.Context, recoverOne func(context.Context) (bool, error), log *slog.Logger) {
	for ctx.Err() == nil {
		step, cancel := context.WithTimeout(ctx, 30*time.Second)
		claimed, err := recoverOne(step)
		cancel()
		if err != nil && ctx.Err() == nil {
			log.WarnContext(ctx, "analytics lease recovery failed")
		}
		if claimed && err == nil {
			continue
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(15 * time.Second):
		}
	}
}

func serve(ctx context.Context, cfg config.Async, engine async.Engine, component string, metrics *deliveryMetrics) {
	log := engine.Log.With("component", component)
	for attempt := 1; ctx.Err() == nil; attempt++ {
		started := time.Now()
		client, err := rabbitmq.Open(ctx, cfg.AMQPURL)
		if err == nil {
			log.InfoContext(ctx, "broker connected")
			engine.Broker = client
			metrics.connected.Add(1)
			if component == "outbox" {
				publish(ctx, client, &engine, cfg.PollInterval)
			} else {
				err = client.Consume(ctx, component, func(ctx context.Context, m async.Message) error {
					busy := metrics.active.WithLabelValues(component)
					busy.Inc()
					defer busy.Dec()
					return engine.Handle(ctx, component, m)
				})
				if err != nil && ctx.Err() == nil {
					log.WarnContext(ctx, "consumer interrupted")
				}
			}
			metrics.connected.Add(-1)
			_ = client.Close()
		}
		if ctx.Err() != nil {
			return
		}
		if time.Since(started) > time.Minute {
			attempt = 1
		}
		delay := async.Backoff(attempt)
		log.WarnContext(ctx, "delivery interrupted, reconnect scheduled", "delay_ms", delay.Milliseconds())
		select {
		case <-ctx.Done():
			return
		case <-time.After(delay):
		}
	}
}

func publish(ctx context.Context, client *rabbitmq.Client, engine *async.Engine, interval time.Duration) {
	for ctx.Err() == nil {
		select {
		case <-client.Done():
			return
		default:
		}
		step, cancel := context.WithTimeout(ctx, engine.Lease)
		sent, err := engine.SendOne(step)
		cancel()
		if err != nil {
			if ctx.Err() == nil {
				engine.Log.WarnContext(ctx, "outbox step failed")
			}
			return
		}
		if sent {
			continue
		}
		select {
		case <-ctx.Done():
			return
		case <-client.Done():
			return
		case <-time.After(interval):
		}
	}
}
