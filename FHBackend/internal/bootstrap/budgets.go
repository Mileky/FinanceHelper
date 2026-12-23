package bootstrap

import (
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	dailydb "FinanceHelperBackend/internal/finance/infrastructure/postgres/daily"
	"FinanceHelperBackend/internal/planning/application/budgets"
	"FinanceHelperBackend/internal/planning/application/plans"
	budgetdb "FinanceHelperBackend/internal/planning/infrastructure/postgres/budgets"
	"FinanceHelperBackend/internal/platform/postgres"
)

func NewBudgets(pool *pgxpool.Pool) *budgets.Service {
	return budgetsWithPlans(pool, NewPlans(pool))
}

func budgetsWithPlans(pool *pgxpool.Pool, service *plans.Service) *budgets.Service {
	work := postgres.NewUnitOfWork[budgets.Ports, struct{}](pool, func(tx pgx.Tx) budgets.Ports {
		return budgets.Ports{
			Budgets: budgetdb.New(tx), Finance: dailydb.Bind(tx),
			Plans: plans.BudgetRecalculator{Ports: bindPlans(tx)},
		}
	})
	return budgets.New(work, service)
}
