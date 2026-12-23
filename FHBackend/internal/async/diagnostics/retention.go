package diagnostics

import (
	"context"

	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/async/diagnostics/internal/dbgen"
)

type RetentionReport struct {
	DryRun         bool  `json:"dry_run"`
	EligibleHourly int64 `json:"eligible_hourly"`
	EligibleDaily  int64 `json:"eligible_daily"`
	RemovedHourly  int64 `json:"removed_hourly"`
	RemovedDaily   int64 `json:"removed_daily"`
}

func RetireJobDetails(ctx context.Context, pool *pgxpool.Pool, apply bool) (RetentionReport, error) {
	r, err := dbgen.New(pool).RetireJobDetails(ctx, apply)
	if err != nil {
		return RetentionReport{}, err
	}
	return RetentionReport{
		DryRun: !apply, EligibleHourly: r.EligibleHourly, EligibleDaily: r.EligibleDaily,
		RemovedHourly: r.RemovedHourly, RemovedDaily: r.RemovedDaily,
	}, nil
}
