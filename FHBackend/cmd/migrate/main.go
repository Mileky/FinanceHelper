package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5/pgconn"

	"FinanceHelperBackend/db"
	"FinanceHelperBackend/internal/platform/config"
)

func main() {
	if len(os.Args) != 2 || (os.Args[1] != "up" && os.Args[1] != "down" && os.Args[1] != "version") {
		fmt.Fprintln(os.Stderr, "usage: migrate up|down|version")
		os.Exit(2)
	}
	if err := run(os.Args[1]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run(action string) error {
	dsn, err := config.LoadMigrationURL()
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	version, err := db.Migrate(ctx, dsn, action)
	if err != nil {
		if pgErr, ok := errors.AsType[*pgconn.PgError](err); ok {
			return fmt.Errorf("migration %s failed (PostgreSQL SQLSTATE %s)", action, pgErr.Code)
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return fmt.Errorf("migration %s failed, check database availability, privileges and migration state", action)
	}
	fmt.Printf("schema version: %d\n", version)
	return nil
}
