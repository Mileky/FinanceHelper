package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"
	"time"
	_ "time/tzdata"

	"FinanceHelperBackend/internal/async/scheduler"
	"FinanceHelperBackend/internal/platform/config"
	"FinanceHelperBackend/internal/platform/logging"
	"FinanceHelperBackend/internal/platform/observability"
	"FinanceHelperBackend/internal/platform/postgres"
)

var (
	version  = "dev"
	errUsage = errors.New("usage: scheduler [--once | --dry-run] [--at RFC3339]")
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	err := run(ctx, os.Args[1:], os.Stdout)
	stop()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		if errors.Is(err, errUsage) {
			os.Exit(2)
		}
		os.Exit(1)
	}
}

type options struct {
	once, dryRun bool
	at           time.Time
}

func parse(args []string) (options, error) {
	var o options
	flags := flag.NewFlagSet("scheduler", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	flags.BoolVar(&o.once, "once", false, "run one check")
	flags.BoolVar(&o.dryRun, "dry-run", false, "preview one check without writing")
	flags.Func("at", "instant in RFC3339", func(v string) error {
		when, err := time.Parse(time.RFC3339, v)
		if err != nil || when.IsZero() || !o.at.IsZero() {
			return errUsage
		}
		o.at = when
		return nil
	})
	if err := flags.Parse(args); err != nil || flags.NArg() != 0 {
		return options{}, errUsage
	}
	o.once = o.once || o.dryRun
	if !o.once && !o.at.IsZero() {
		return options{}, errUsage
	}
	return o, nil
}

func run(ctx context.Context, args []string, out io.Writer) error {
	opts, err := parse(args)
	if err != nil {
		return err
	}
	cfg, err := config.LoadAsync("scheduler")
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

	log := logging.NewProcess(out, "finance-scheduler", cfg.Environment, version, cfg.LogFormat, cfg.LogLevel)
	svc := scheduler.NewWithDebtReminders(pool, cfg.DebtReminderDays)
	if opts.once {
		cfg.MetricsAddr = ""
	}
	return monitor.Run(ctx, cfg.MetricsAddr, pool, nil, func(ctx context.Context) error {
		for {
			at := opts.at
			if at.IsZero() {
				at = time.Now()
			}
			check, stop := context.WithTimeout(ctx, 10*time.Second)
			var slots []scheduler.Slot
			var err error
			if opts.once && !opts.dryRun {
				slots, err = svc.RunOnce(check, at)
			} else {
				slots, err = svc.Tick(check, at, opts.dryRun)
			}
			stop()
			if ctx.Err() != nil {
				return nil
			}
			if opts.once {
				if err != nil {
					return errors.New("scheduler check failed")
				}
				return json.NewEncoder(out).Encode(struct {
					DryRun bool             `json:"dry_run"`
					Slots  []scheduler.Slot `json:"slots"`
				}{opts.dryRun, slots})
			}
			if err != nil {
				log.Error("scheduler check failed")
			} else if len(slots) > 0 {
				log.Info("scheduler checks scheduled", "slots", slots)
			}
			select {
			case <-ctx.Done():
				return nil
			case <-time.After(time.Minute):
			}
		}
	})
}
