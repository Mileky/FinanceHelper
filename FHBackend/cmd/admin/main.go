package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/signal"
	"syscall"

	"FinanceHelperBackend/internal/identity/infrastructure/access"
)

var errUsage = errors.New("usage: admin jwt-keygen --dir <directory> --kid <key-id>\n" +
	"       admin check-deletion --user-id <uuid>\n" +
	"       admin seed-demo [--verify]\n" +
	"       admin forecast-quality\n" +
	"       admin reconcile-ledger\n" +
	"       admin reconcile-analytics [--repair]\n" +
	"       admin prune-jobs [--apply]\n" +
	"       admin async-status\n" +
	"       admin replay --event-id <uuid> --actor <code> --reason <code>\n" +
	"       admin replay --queue analytics|scheduler|imports|notifications [--discard-invalid] --actor <code> --reason <code>")

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	err := run(ctx, os.Args[1:], os.Stdout)
	stop()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
	}
	os.Exit(exitCode(err))
}

func exitCode(err error) int {
	switch {
	case err == nil:
		return 0
	case errors.Is(err, errUsage):
		return 2
	default:
		return 1
	}
}

func run(ctx context.Context, args []string, out io.Writer) error {
	if len(args) == 0 {
		return errUsage
	}
	switch args[0] {
	case "forecast-quality":
		if len(args) != 1 {
			return errUsage
		}
		return forecastQuality(ctx, out)
	case "async-status", "replay":
		return asyncCommand(ctx, args, out)
	case "prune-jobs":
		if len(args) > 2 || len(args) == 2 && args[1] != "--apply" {
			return errUsage
		}
		return retireJobs(ctx, out, len(args) == 2)
	case "reconcile-analytics":
		if len(args) > 2 || len(args) == 2 && args[1] != "--repair" {
			return errUsage
		}
		return reconcileAnalytics(ctx, out, len(args) == 2)
	case "seed-demo":
		if len(args) > 2 || len(args) == 2 && args[1] != "--verify" {
			return errUsage
		}
		return seedDemo(ctx, out, len(args) == 2)
	case "reconcile-ledger":
		if len(args) != 1 {
			return errUsage
		}
		return reconcileLedger(ctx, out)
	case "check-deletion":
		return checkDeletion(ctx, args[1:], out)
	case "jwt-keygen":
		return keygen(args[1:], out)
	default:
		return errUsage
	}
}

func keygen(args []string, out io.Writer) error {
	flags := flag.NewFlagSet("jwt-keygen", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	dir := flags.String("dir", "", "key directory")
	kid := flags.String("kid", "", "key identifier")
	if err := flags.Parse(args); err != nil || flags.NArg() != 0 || *dir == "" || *kid == "" {
		return errUsage
	}
	if err := access.Generate(*dir, *kid); err != nil {
		return err
	}
	_, err := fmt.Fprintln(out, "JWT key pair created")
	return err
}
