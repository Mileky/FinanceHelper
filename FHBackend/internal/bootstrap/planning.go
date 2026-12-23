package bootstrap

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/analytics/application"
	"FinanceHelperBackend/internal/analytics/indicators"
	analyticsdb "FinanceHelperBackend/internal/analytics/infrastructure/postgres"
	"FinanceHelperBackend/internal/bootstrap/importjobs"
	calendar "FinanceHelperBackend/internal/calendar/application"
	debts "FinanceHelperBackend/internal/debts/application"
	debtdb "FinanceHelperBackend/internal/debts/infrastructure/postgres"
	"FinanceHelperBackend/internal/finance/application/daily"
	dailydb "FinanceHelperBackend/internal/finance/infrastructure/postgres/daily"
	"FinanceHelperBackend/internal/imports/application"
	"FinanceHelperBackend/internal/intelligence/forecast"
	"FinanceHelperBackend/internal/intelligence/infrastructure/forecastdb"
	"FinanceHelperBackend/internal/notifications"
	"FinanceHelperBackend/internal/planning/application/budgets"
	"FinanceHelperBackend/internal/planning/application/funds"
	"FinanceHelperBackend/internal/planning/application/plans"
	budgetdb "FinanceHelperBackend/internal/planning/infrastructure/postgres/budgets"
	fundsdb "FinanceHelperBackend/internal/planning/infrastructure/postgres/funds"
	plandb "FinanceHelperBackend/internal/planning/infrastructure/postgres/plans"
	"FinanceHelperBackend/internal/platform/postgres"
)

type financialAPI struct {
	notifications *notifications.Service
	analytics     *analytics.Service
	daily         *daily.Service
	calendar      *calendar.Service
	budgets       *budgets.Service
	debts         *debts.Service
	funds         *funds.Service
	plans         *plans.Service
	imports       *imports.Service
}

func newFinancialAPI(pool *pgxpool.Pool) *financialAPI {
	return newFinancialAPIWithLimit(pool, 0, 3, NewPlans(pool))
}

func newFinancialAPIWithLimit(pool *pgxpool.Pool, limit int, leadDays int32, service *plans.Service) *financialAPI {
	return &financialAPI{
		notifications: notifications.NewWithLeadDays(pool, leadDays),
		analytics:     analytics.New(analyticsdb.New(pool)),
		daily:         NewDaily(pool), calendar: NewCalendar(pool), budgets: budgetsWithPlans(pool, service),
		debts: NewDebts(pool), funds: NewFunds(pool), plans: service, imports: importjobs.New(pool, nil, limit),
	}
}

func NewFunds(pool *pgxpool.Pool) *funds.Service {
	work := postgres.NewUnitOfWork[funds.Ports, struct{}](pool, func(tx pgx.Tx) funds.Ports {
		return funds.Ports{Finance: dailydb.Bind(tx), Funds: fundsdb.New(tx)}
	})
	return funds.New(work)
}

func NewPlans(pool *pgxpool.Pool) *plans.Service {
	return plans.New(postgres.NewUnitOfWork[plans.Ports, struct{}](pool, bindPlans))
}

func plansWithForecast(pool *pgxpool.Pool, predictor forecast.ExpenseForecaster) *plans.Service {
	work := postgres.NewUnitOfWork[plans.Ports, struct{}](pool, func(tx pgx.Tx) plans.Ports {
		p := bindPlans(tx)
		p.Expenses = forecastdb.Source{Tx: tx}
		return p
	})
	return plans.NewWithPredictor(work, predictor)
}

func plansWithShadow(pool *pgxpool.Pool, version string) *plans.Service {
	return plans.New(postgres.NewUnitOfWork[plans.Ports, struct{}](pool, func(tx pgx.Tx) plans.Ports {
		p := bindPlans(tx)
		if version != "" {
			p.Outlooks = plandb.NewShadow(tx, version)
		}
		return p
	}))
}

func bindPlans(tx pgx.Tx) plans.Ports {
	store := plandb.New(tx)
	return plans.Ports{
		Decisions: plandb.Decisions{Store: store, OfferRedirect: notifications.OfferRedirect, CloseRedirect: notifications.CloseRedirect},
		Obligations: func(ctx context.Context, owner string, month, today time.Time) (debts.MonthlyObligations, error) {
			return indicators.Obligations(ctx, tx, owner, month, today)
		},
		Store: store, Outlooks: store, Finance: dailydb.Bind(tx), Funds: fundsdb.New(tx),
		Budgets: budgetdb.New(tx), Debts: debtdb.New(tx),
	}
}
