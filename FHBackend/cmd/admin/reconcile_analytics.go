package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"time"

	analyticsdb "FinanceHelperBackend/internal/analytics/infrastructure/postgres"
	"FinanceHelperBackend/internal/platform/config"
	"FinanceHelperBackend/internal/platform/postgres"
)

func reconcileAnalytics(ctx context.Context, out io.Writer, repair bool) error {
	dsn, err := config.LoadWorkerURL()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 2*time.Minute)
	defer cancel()
	pool, err := postgres.Open(ctx, dsn)
	if err != nil {
		return err
	}
	defer pool.Close()
	report, err := analyticsdb.New(pool).Reconcile(ctx, repair)
	if err != nil {
		return errors.New("unable to reconcile monthly reports")
	}
	if err = json.NewEncoder(out).Encode(report); err != nil {
		return errors.New("unable to write analytics report")
	}
	if report.Unresolved > 0 {
		return errors.New("monthly reports require attention")
	}
	return nil
}
