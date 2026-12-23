package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"time"

	"FinanceHelperBackend/internal/async/diagnostics"
	"FinanceHelperBackend/internal/platform/config"
	"FinanceHelperBackend/internal/platform/postgres"
)

func retireJobs(ctx context.Context, out io.Writer, apply bool) error {
	dsn, err := config.LoadMigrationURL()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	pool, err := postgres.Open(ctx, dsn)
	if err != nil {
		return err
	}
	defer pool.Close()
	report, err := diagnostics.RetireJobDetails(ctx, pool, apply)
	if err != nil {
		return errors.New("unable to check or retire completed job details")
	}
	if err = json.NewEncoder(out).Encode(report); err != nil {
		return errors.New("unable to write job retention report")
	}
	return nil
}
