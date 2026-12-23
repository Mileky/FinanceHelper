package importjobs

import (
	"context"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	calendardb "FinanceHelperBackend/internal/calendar/infrastructure/postgres"
	debtdb "FinanceHelperBackend/internal/debts/infrastructure/postgres"
	"FinanceHelperBackend/internal/finance/application/daily"
	dailydb "FinanceHelperBackend/internal/finance/infrastructure/postgres/daily"
	"FinanceHelperBackend/internal/imports/application"
	importdb "FinanceHelperBackend/internal/imports/infrastructure/postgres"
	"FinanceHelperBackend/internal/platform/postgres"
)

func New(pool *pgxpool.Pool, predictor imports.Predictor, limit int) *imports.Service {
	work := postgres.NewUnitOfWork[imports.Ports, struct{}](pool, func(tx pgx.Tx) imports.Ports {
		return imports.Ports{
			Finance: dailydb.Bind(tx), Store: importdb.New(tx), Calendar: calendardb.New(tx), Debts: debtdb.New(tx),
			Failure: importdb.Failure,
			BindImport: func(ctx context.Context, owner, batch, key string) (daily.Session, error) {
				return dailydb.BindImport(ctx, tx, owner, batch, key)
			},
		}
	})
	return imports.New(work, predictor, limit)
}
