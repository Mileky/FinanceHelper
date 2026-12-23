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

func forecastQuality(ctx context.Context, out io.Writer) error {
	dsn, err := config.LoadDatabaseURL()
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
	report, err := analyticsdb.ForecastQuality(ctx, pool, time.Now())
	if err != nil {
		return errors.New("unable to evaluate closed forecasts")
	}
	enc := json.NewEncoder(out)
	enc.SetIndent("", "  ")
	return enc.Encode(report)
}
