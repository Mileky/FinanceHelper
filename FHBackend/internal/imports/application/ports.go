package imports

import (
	"context"

	"FinanceHelperBackend/internal/async"
	calendar "FinanceHelperBackend/internal/calendar/application"
	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/imports/domain/statement"
	"FinanceHelperBackend/internal/planning/application/budgets"
)

type Work interface {
	WithinIdempotent(context.Context, func(context.Context, Ports) (struct{}, error)) (struct{}, error)
}

type Ports struct {
	Store      Store
	Finance    daily.Ports
	Failure    func(error) (string, *Reduction)
	BindImport func(ctx context.Context, owner, batch, key string) (daily.Session, error)
	Calendar   calendar.Store
	Debts      debts.Store
}

type Store interface {
	LockOwner(context.Context, string) error
	RecentCount(context.Context, string) (int, error)
	Template(context.Context, string, string) (Template, error)
	Templates(context.Context, string, string, int) ([]Template, error)
	SaveTemplate(context.Context, string, Template) error
	Batch(context.Context, string, string) (Batch, error)
	Batches(context.Context, string, string, int) ([]Batch, error)
	SaveBatch(context.Context, Batch) error
	Counts(context.Context, string, string) (Counts, error)
	DeliveryPhase(ctx context.Context, owner, batch string, revision int64) (string, error)
	Rows(ctx context.Context, owner, batch string, after, limit int, status string) ([]Row, error)
	SaveRows(context.Context, Batch, []Row) error
	Rules(context.Context, string) (map[string][]daily.Rule, error)
	Budget(ctx context.Context, owner, month string) (*budgets.Version, budgets.Actuals, error)
	Matches(context.Context, Batch, []Row) (map[int][]Candidate, error)
	TransferConflicts(ctx context.Context, owner, batch string, parts []TransferPart) (bool, error)
	Card(ctx context.Context, owner, id string) (CardSource, error)
	CardPostingRevision(ctx context.Context, batch Batch, d Decision) (int64, error)
	CardPurchaseID(ctx context.Context, batch Batch, d Decision) (string, error)
	ValidateLink(context.Context, string, Row) error
	Enqueue(ctx context.Context, b Batch, kind, request string) error
	Processable(context.Context, async.Event) (bool, error)
	Remember(context.Context, async.Event) error
	NextGroup(ctx context.Context, owner, batch string) ([]Row, error)
	RecordFact(context.Context, Batch, Row) error
}

type Predictor interface {
	Suggest(context.Context, []statement.Row) (map[int]Prediction, error)
}
type Prediction struct{ SystemCode, Version string }
type Service struct {
	work      Work
	predictor Predictor
	rate      int
}

func New(work Work, p Predictor, perMinute int) *Service {
	if perMinute < 1 {
		perMinute = 20
	}
	return &Service{work: work, predictor: p, rate: perMinute}
}
