package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"time"

	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	"FinanceHelperBackend/internal/platform/config"
	"FinanceHelperBackend/internal/platform/postgres"
)

var errLedgerIssues = errors.New("inconsistencies found in Ledger")

func reconcileLedger(ctx context.Context, out io.Writer) error {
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

	issues, err := financedb.NewReader(pool).Reconcile(ctx)
	if err != nil {
		return errors.New("unable to reconcile Ledger")
	}
	return writeLedgerReport(out, issues)
}

func writeLedgerReport(out io.Writer, issues []financedb.LedgerIssue) error {
	report := struct {
		Issues []financedb.LedgerIssue `json:"issues"`
	}{Issues: issues}
	if err := json.NewEncoder(out).Encode(report); err != nil {
		return errors.New("unable to write Ledger report")
	}
	if len(issues) != 0 {
		return errLedgerIssues
	}
	return nil
}
