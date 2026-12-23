package bootstrap

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/analytics/indicators"
	debts "FinanceHelperBackend/internal/debts/application"
	debtdb "FinanceHelperBackend/internal/debts/infrastructure/postgres"
	dailydb "FinanceHelperBackend/internal/finance/infrastructure/postgres/daily"
	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/platform/postgres"
)

func NewDebts(pool *pgxpool.Pool) *debts.Service {
	work := postgres.NewUnitOfWork[debts.Ports, struct{}](pool, func(tx pgx.Tx) debts.Ports {
		return debts.Ports{
			Plans: plans.DebtResources{Ports: bindPlans(tx)},
			Debts: debtdb.New(tx), Finance: dailydb.Bind(tx),
			Obligations: func(ctx context.Context, owner string, month, today time.Time) (debts.MonthlyObligations, error) {
				return indicators.Obligations(ctx, tx, owner, month, today)
			},
		}
	})
	return debts.New(work)
}
