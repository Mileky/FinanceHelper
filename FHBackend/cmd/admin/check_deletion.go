package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"time"

	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	analyticsdb "FinanceHelperBackend/internal/analytics/infrastructure/postgres"
	"FinanceHelperBackend/internal/async/diagnostics"
	calendardb "FinanceHelperBackend/internal/calendar/infrastructure/postgres"
	debtdb "FinanceHelperBackend/internal/debts/infrastructure/postgres"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	dailydb "FinanceHelperBackend/internal/finance/infrastructure/postgres/daily"
	identitydb "FinanceHelperBackend/internal/identity/infrastructure/postgres"
	importdb "FinanceHelperBackend/internal/imports/infrastructure/postgres"
	budgetdb "FinanceHelperBackend/internal/planning/infrastructure/postgres/budgets"
	fundsdb "FinanceHelperBackend/internal/planning/infrastructure/postgres/funds"
	plandb "FinanceHelperBackend/internal/planning/infrastructure/postgres/plans"
	"FinanceHelperBackend/internal/platform/config"
	"FinanceHelperBackend/internal/platform/postgres"
)

var errDataPresent = errors.New("records still exist for this ID in Identity, Ledger, Daily Finance, Async, Calendar, Budgets, Debts, Planning, Imports or Analytics")

func checkDeletion(ctx context.Context, args []string, out io.Writer) error {
	id, err := deletionUserID(args)
	if err != nil {
		return err
	}
	dsn, err := config.LoadDatabaseURL()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	pool, err := postgres.Open(ctx, dsn)
	if err != nil {
		return err
	}
	defer pool.Close()

	for _, check := range deletionChecks(ctx, pool, id) {
		present, err := check.present()
		if err != nil {
			return fmt.Errorf("unable to check %s tables", check.module)
		}
		if present {
			return errDataPresent
		}
	}
	_, err = fmt.Fprintln(out, "No Identity, Ledger, Daily Finance, Async, Calendar, Budgets, Debts, Planning, Imports or Analytics records found for this ID in the current database")
	return err
}

func deletionUserID(args []string) (pgtype.UUID, error) {
	flags := flag.NewFlagSet("check-deletion", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	userID := flags.String("user-id", "", "user UUID")
	if err := flags.Parse(args); err != nil || flags.NArg() != 0 {
		return pgtype.UUID{}, errUsage
	}
	var id pgtype.UUID
	if err := id.Scan(*userID); err != nil || id.Bytes == [16]byte{} || id.String() != *userID {
		return pgtype.UUID{}, errUsage
	}
	return id, nil
}

type deletionCheck struct {
	module  string
	present func() (bool, error)
}

func deletionChecks(ctx context.Context, pool *pgxpool.Pool, id pgtype.UUID) []deletionCheck {
	userID := id.String()
	return []deletionCheck{
		{"Identity", func() (bool, error) { return identitydb.New(pool).IdentityDataPresent(ctx, userID) }},
		{"Ledger", func() (bool, error) { return financedb.NewReader(pool).LedgerDataPresent(ctx, userID) }},
		{"Daily Finance", func() (bool, error) { return dailydb.DataPresent(ctx, pool, userID) }},
		{"Async", func() (bool, error) { return diagnostics.New(pool).DataPresent(ctx, id) }},
		{"Calendar", func() (bool, error) { return calendardb.DataPresent(ctx, pool, userID) }},
		{"Budgets", func() (bool, error) { return budgetdb.DataPresent(ctx, pool, userID) }},
		{"Debts", func() (bool, error) { return debtdb.DataPresent(ctx, pool, userID) }},
		{"goal and reserve", func() (bool, error) { return fundsdb.DataPresent(ctx, pool, userID) }},
		{"plan", func() (bool, error) { return plandb.DataPresent(ctx, pool, userID) }},
		{"Imports", func() (bool, error) { return importdb.DataPresent(ctx, pool, userID) }},
		{"Analytics", func() (bool, error) { return analyticsdb.DataPresent(ctx, pool, userID) }},
	}
}
