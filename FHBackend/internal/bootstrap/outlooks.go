package bootstrap

import (
	"context"
	"log/slog"
	"time"

	"FinanceHelperBackend/internal/planning/application/plans"
	plandb "FinanceHelperBackend/internal/planning/infrastructure/postgres/plans"
	"github.com/jackc/pgx/v5/pgxpool"
)

func runOutlooks(ctx context.Context, pool *pgxpool.Pool, service *plans.Service, log *slog.Logger, quality *forecastMonitor) {
	tick := time.NewTicker(time.Hour)
	defer tick.Stop()
	for {
		after := ""
		for ctx.Err() == nil {
			rows, err := plandb.DueOutlooks(ctx, pool, after)
			if err != nil {
				log.WarnContext(ctx, "forecast schedule unavailable")
				break
			}
			if len(rows) == 0 {
				break
			}
			for _, owner := range rows {
				after = owner
				check, cancel := context.WithTimeout(ctx, 15*time.Second)
				err = service.RefreshOutlook(check, owner)
				cancel()
				if ctx.Err() != nil {
					return
				}
				if err != nil {
					log.WarnContext(ctx, "daily forecast deferred")
				}
			}
		}
		quality.refresh(ctx, pool, log)
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
		}
	}
}
