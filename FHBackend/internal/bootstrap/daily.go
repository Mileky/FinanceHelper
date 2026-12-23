package bootstrap

import (
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/finance/application/daily"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	dailydb "FinanceHelperBackend/internal/finance/infrastructure/postgres/daily"
	"FinanceHelperBackend/internal/platform/postgres"
)

func NewDaily(pool *pgxpool.Pool) *daily.Service {
	work := postgres.NewUnitOfWork[daily.Ports, struct{}](pool, dailydb.Bind)
	return daily.New(work, financedb.NewReader(pool))
}
