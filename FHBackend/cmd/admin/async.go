package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"io"
	"strconv"
	"time"

	"FinanceHelperBackend/internal/async"
	"FinanceHelperBackend/internal/async/diagnostics"
	"FinanceHelperBackend/internal/async/rabbitmq"
	"FinanceHelperBackend/internal/platform/config"
	"FinanceHelperBackend/internal/platform/postgres"
)

var errBrokerUnavailable = errors.New("RabbitMQ unavailable")

type asyncOptions struct {
	process, actor, reason, eventID, queue string
	discardInvalid                         bool
}

func parseAsync(args []string) (asyncOptions, error) {
	if len(args) == 1 && args[0] == "async-status" {
		return asyncOptions{process: "metrics"}, nil
	}
	if len(args) == 0 || args[0] != "replay" {
		return asyncOptions{}, errUsage
	}

	var o asyncOptions
	flags := flag.NewFlagSet("replay", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	bind := func(name string, dst *string) {
		flags.Func(name, "", func(v string) error {
			if *dst != "" || v == "" {
				return errUsage
			}
			*dst = v
			return nil
		})
	}
	bind("actor", &o.actor)
	bind("reason", &o.reason)
	bind("event-id", &o.eventID)
	bind("queue", &o.queue)
	var hasDiscard bool
	flags.BoolFunc("discard-invalid", "", func(v string) error {
		if hasDiscard {
			return errUsage
		}
		discard, err := strconv.ParseBool(v)
		hasDiscard, o.discardInvalid = true, discard
		return err
	})
	if err := flags.Parse(args[1:]); err != nil || flags.NArg() != 0 || !diagnostics.ValidCode(o.actor) || !diagnostics.ValidCode(o.reason) {
		return asyncOptions{}, errUsage
	}
	switch {
	case async.ValidID(o.eventID) && o.queue == "" && !hasDiscard:
		o.process = "reset"
	case o.eventID == "" && async.ActiveQueue(o.queue):
		o.process = "replay"
	default:
		return asyncOptions{}, errUsage
	}
	return o, nil
}

func asyncCommand(ctx context.Context, args []string, out io.Writer) error {
	opts, err := parseAsync(args)
	if err != nil {
		return err
	}
	cfg, err := config.LoadAsync(opts.process)
	if err != nil {
		return err
	}
	startup, cancel := context.WithTimeout(ctx, cfg.StartupTimeout)
	pool, err := postgres.Open(startup, cfg.DatabaseURL)
	cancel()
	if err != nil {
		return errors.New("unable to connect to PostgreSQL")
	}
	defer pool.Close()

	svc := diagnostics.New(pool)
	if opts.process == "reset" {
		reset, stop := context.WithTimeout(ctx, 5*time.Second)
		defer stop()
		if err := svc.Reset(reset, opts.eventID, opts.actor, opts.reason); err != nil {
			return errors.New("unable to reset exhausted outbox event")
		}
		return writeProcessed(out, true)
	}

	connect, stop := context.WithTimeout(ctx, cfg.StartupTimeout)
	broker, openErr := rabbitmq.Open(connect, cfg.AMQPURL)
	stop()
	var inspector diagnostics.Inspector
	if openErr == nil {
		defer func() { _ = broker.Close() }()
		inspector = broker
	}
	command, finish := context.WithTimeout(ctx, 30*time.Second)
	defer finish()
	if opts.process == "metrics" {
		report, err := svc.Status(command, inspector)
		if err != nil {
			return errors.New("unable to read async status")
		}
		if err := json.NewEncoder(out).Encode(report); err != nil {
			return errors.New("unable to write async status")
		}
		if openErr != nil || !report.BrokerAvailable {
			return errBrokerUnavailable
		}
		return nil
	}
	if openErr != nil {
		return errBrokerUnavailable
	}
	processed, err := svc.Replay(command, broker, opts.queue, opts.actor, opts.reason, opts.discardInvalid)
	if err != nil {
		return errors.New("unable to complete queue replay")
	}
	return writeProcessed(out, processed)
}

func writeProcessed(out io.Writer, processed bool) error {
	if err := json.NewEncoder(out).Encode(struct {
		Processed bool `json:"processed"`
	}{processed}); err != nil {
		return errors.New("unable to write replay result")
	}
	return nil
}
