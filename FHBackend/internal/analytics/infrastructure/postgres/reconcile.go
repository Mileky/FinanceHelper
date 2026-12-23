package analyticsdb

import (
	"context"
	"encoding/json"
	"errors"
	"reflect"

	"github.com/jackc/pgx/v5"

	"FinanceHelperBackend/internal/analytics/actuals"
	"FinanceHelperBackend/internal/analytics/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/finance/domain/money"
)

var errMismatch = errors.New("monthly facts disagree with ledger")

type Reconciliation struct {
	Checked    int            `json:"checked"`
	Repaired   int            `json:"repaired"`
	Unresolved int            `json:"unresolved"`
	Findings   map[string]int `json:"findings"`
}

func (s *Store) Reconcile(ctx context.Context, repair bool) (Reconciliation, error) {
	result := Reconciliation{Findings: map[string]int{}}
	keys, err := s.q.AllMonths(ctx)
	if err != nil {
		return result, err
	}
	for _, k := range keys {
		var finding string
		var fixed bool
		err := s.snapshot(ctx, func(ctx context.Context, tx pgx.Tx) error {
			var err error
			finding, fixed, err = checkMonth(ctx, tx, k, repair)
			return err
		})
		if err != nil {
			return result, err
		}
		result.Checked++
		if finding != "" {
			result.Findings[finding]++
			if fixed {
				result.Repaired++
			} else {
				result.Unresolved++
			}
		}
	}
	return result, nil
}

func checkMonth(ctx context.Context, tx pgx.Tx, k dbgen.AnalyticsSourceMonth, repair bool) (string, bool, error) {
	q := dbgen.New(tx)
	exists, err := q.HasOwner(ctx, k.OwnerID)
	if err != nil || !exists {
		return "", false, err
	}
	row, err := q.ReadMonth(ctx, dbgen.ReadMonthParams(k))
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return "", false, err
	}
	fresh, err := actuals.Get(ctx, tx, k.OwnerID.String(), k.YearMonth.Time, actuals.Filter{})
	var issue string
	if errors.Is(err, money.ErrRange) {
		issue = "OUT_OF_RANGE"
	} else if err != nil {
		return "", false, err
	} else {
		ok, err := actuals.Check(ctx, tx, k.OwnerID.String(), k.YearMonth.Time, fresh)
		if err != nil {
			return "", false, err
		}
		var stored actuals.Report
		switch {
		case !ok:
			issue = "LEDGER_MISMATCH"
		case row.SourceVersion == 0:
			issue = "MISSING"
		case row.ProjectionVersion != row.SourceVersion:
			issue = "STALE"
		case row.Failed || json.Unmarshal(row.Snapshot, &stored) != nil || !reflect.DeepEqual(stored, fresh):
			issue = "MISMATCH"
		}
	}
	if !repair || issue == "" {
		return issue, false, nil
	}

	fixed := issue != "LEDGER_MISMATCH" && issue != "OUT_OF_RANGE"
	if fixed {
		raw, err := json.Marshal(fresh)
		if err != nil {
			return issue, false, err
		}
		if err = q.RepairMonth(ctx, dbgen.RepairMonthParams{OwnerID: k.OwnerID, YearMonth: k.YearMonth, Snapshot: raw}); err != nil {
			return issue, false, err
		}
	} else if err = q.MarkMismatch(ctx, dbgen.MarkMismatchParams(k)); err != nil {
		return issue, false, err
	}
	err = q.AuditMonth(ctx, dbgen.AuditMonthParams{OwnerID: k.OwnerID, YearMonth: k.YearMonth, SourceVersion: row.SourceVersion, Finding: issue, Repaired: fixed})
	return issue, fixed, err
}
