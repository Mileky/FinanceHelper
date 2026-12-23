package bootstrap

import (
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/finance/application"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	"FinanceHelperBackend/internal/platform/postgres"
)

func NewLedger(pool *pgxpool.Pool) *application.Service {
	work := postgres.NewUnitOfWork[application.LedgerPoster, application.Result](pool, financedb.BindLedger)
	return application.New(work, financedb.NewReader(pool))
}
