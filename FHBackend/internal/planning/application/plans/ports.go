package plans

import (
	"context"
	"time"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/intelligence/forecast"
	"FinanceHelperBackend/internal/planning/application/budgets"
	"FinanceHelperBackend/internal/planning/application/funds"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

type Scheduled struct {
	Event                 plancalc.Event
	Revision              int64
	DebtID, InstallmentID string
}

type Flow struct {
	Month, Kind, SystemCode, UserCategoryID, GoalID string
	Necessity                                       bool
	Amount                                          money.Money
}

type Store interface {
	LockOwner(context.Context, string) error
	Cash(context.Context, string) ([]Account, int64, error)
	Scheduled(ctx context.Context, owner string, until time.Time) ([]Scheduled, error)
	CashFlows(ctx context.Context, owner, from, to string) ([]Flow, error)
	SavingFlows(ctx context.Context, owner, zone string, since time.Time) ([]Flow, error)
	ApprovedRevision(context.Context, string) (int64, error)
	LatestPlan(ctx context.Context, owner string) (Version, error)
	BudgetPlanVariants(ctx context.Context, owner, month string, approved int64) ([]BudgetPlanVariant, error)
	Append(ctx context.Context, owner string, v Version, correlation string) error
	ProjectSavings(ctx context.Context, owner, zone string, v Version) error
	Get(ctx context.Context, owner, id string) (Version, error)
	List(ctx context.Context, owner string, scenario bool, f daily.Filter) ([]Version, error)
	AddAdvice(ctx context.Context, owner string, rec Recommendation, key [32]byte) error
	Advice(ctx context.Context, owner, id string, f daily.Filter) ([]Recommendation, error)
	Decide(ctx context.Context, owner string, rec Recommendation) error
}

type Forecasts interface {
	Lookup(ctx context.Context, owner, asOf, month string, sequence int64) (*Forecast, error)
}

type Forecast struct {
	Version                  string
	Essential, Discretionary money.Money
}

type OutlookStore interface {
	SaveOutlook(ctx context.Context, owner string, run Outlook, inputs []byte) (Outlook, error)
	Outlooks(ctx context.Context, owner string, filter daily.Filter) ([]Outlook, error)
	OutlookClock(ctx context.Context, owner string) (string, time.Time, error)
}

type Ports struct {
	Expenses interface {
		Prepare(ctx context.Context, owner, asOf string) (forecast.Input, error)
		Active(ctx context.Context, version, artifact string) bool
	}
	Decisions   DebtDecisions
	Obligations func(ctx context.Context, owner string, month, today time.Time) (debts.MonthlyObligations, error)
	Outlooks    OutlookStore
	Store       Store
	Finance     daily.Ports
	Funds       interface {
		Read(context.Context, string, string) (funds.State, error)
	}
	Budgets interface {
		Current(context.Context, string, string) (budgets.State, error)
	}
	Debts interface {
		List(context.Context, string) ([]debts.Debt, error)
		Scenario(context.Context, string, string) (debts.Scenario, error)
	}
	Forecasts Forecasts
}

type Work interface {
	WithinIdempotent(context.Context, func(context.Context, Ports) (struct{}, error)) (struct{}, error)
}

type Service struct {
	work      Work
	predictor forecast.ExpenseForecaster
}

func New(work Work) *Service { return &Service{work: work} }

func NewWithPredictor(work Work, predictor forecast.ExpenseForecaster) *Service {
	return &Service{work: work, predictor: predictor}
}
