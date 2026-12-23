package bootstrap

import (
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	calendar "FinanceHelperBackend/internal/calendar/application"
	calendardb "FinanceHelperBackend/internal/calendar/infrastructure/postgres"
	dailydb "FinanceHelperBackend/internal/finance/infrastructure/postgres/daily"
	"FinanceHelperBackend/internal/platform/postgres"
)

func NewCalendar(pool *pgxpool.Pool) *calendar.Service {
	return calendar.New(postgres.NewUnitOfWork[calendar.Ports, struct{}](pool, func(tx pgx.Tx) calendar.Ports {
		return calendar.Ports{Calendar: calendardb.New(tx), Finance: dailydb.Bind(tx)}
	}))
}
