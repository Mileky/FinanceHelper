package importdb

import (
	"context"
	"encoding/json"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/async"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/imports/application"
	"FinanceHelperBackend/internal/imports/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/planning/application/budgets"
	budgetdb "FinanceHelperBackend/internal/planning/infrastructure/postgres/budgets"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

type Store struct {
	q       *dbgen.Queries
	budgets *budgetdb.Store
}

func New(tx pgx.Tx) *Store { return &Store{q: dbgen.New(tx), budgets: budgetdb.New(tx)} }

func (s *Store) Budget(ctx context.Context, owner, month string) (*budgets.Version, budgets.Actuals, error) {
	state, err := s.budgets.Current(ctx, owner, month)
	if err != nil || state.Approved == nil {
		return nil, budgets.Actuals{}, err
	}
	spend, err := s.budgets.Spend(ctx, owner, month)
	return state.Approved, spend, err
}

func dbError(err error) error {
	if errors.Is(err, pgx.ErrNoRows) {
		return daily.ErrNotFound
	}
	if e, ok := errors.AsType[*pgconn.PgError](err); ok && e.Code == "23505" {
		return daily.ErrConflict
	}
	return err
}
func affected(n int64, err error) error {
	if err != nil {
		return dbError(err)
	}
	if n != 1 {
		return daily.ErrConflict
	}
	return nil
}
func one[T any](raw []byte, err error) (T, error) {
	var result T
	if err != nil {
		return result, dbError(err)
	}
	err = json.Unmarshal(raw, &result)
	return result, err
}
func many[T any](raw [][]byte, err error) ([]T, error) {
	if err != nil {
		return nil, dbError(err)
	}
	result := make([]T, len(raw))
	for i, r := range raw {
		if err := json.Unmarshal(r, &result[i]); err != nil {
			return nil, err
		}
	}
	return result, nil
}

func (s *Store) LockOwner(ctx context.Context, id string) error {
	return s.q.LockOwner(ctx, platformdb.UUID(id))
}
func (s *Store) RecentCount(ctx context.Context, owner string) (int, error) {
	n, err := s.q.RecentCount(ctx, platformdb.UUID(owner))
	return int(n), err
}
func (s *Store) Template(ctx context.Context, owner, id string) (imports.Template, error) {
	return one[imports.Template](s.q.Template(ctx, dbgen.TemplateParams{OwnerID: platformdb.UUID(owner), ID: platformdb.UUID(id)}))
}
func (s *Store) Templates(ctx context.Context, owner, cursor string, n int) ([]imports.Template, error) {
	if cursor == "" {
		cursor = "00000000-0000-0000-0000-000000000000"
	}
	return many[imports.Template](s.q.Templates(ctx, dbgen.TemplatesParams{
		OwnerID: platformdb.UUID(owner), AfterID: platformdb.UUID(cursor), MaxRows: int32(n),
	}))
}
func (s *Store) SaveTemplate(ctx context.Context, owner string, t imports.Template) error {
	raw, err := json.Marshal(t)
	if err != nil {
		return err
	}
	return affected(s.q.SaveTemplate(ctx, dbgen.SaveTemplateParams{OwnerID: platformdb.UUID(owner), Doc: raw}))
}
func (s *Store) Batch(ctx context.Context, owner, id string) (imports.Batch, error) {
	return one[imports.Batch](s.q.Batch(ctx, dbgen.BatchParams{OwnerID: platformdb.UUID(owner), ID: platformdb.UUID(id)}))
}
func (s *Store) Batches(ctx context.Context, owner, cursor string, n int) ([]imports.Batch, error) {
	return many[imports.Batch](s.q.Batches(ctx, dbgen.BatchesParams{OwnerID: platformdb.UUID(owner), CursorID: platformdb.UUID(cursor), MaxRows: int32(n)}))
}
func (s *Store) SaveBatch(ctx context.Context, b imports.Batch) error {
	raw, err := json.Marshal(b)
	if err != nil {
		return err
	}
	return affected(s.q.SaveBatch(ctx, raw))
}
func (s *Store) Counts(ctx context.Context, owner, id string) (imports.Counts, error) {
	return one[imports.Counts](s.q.Counts(ctx, dbgen.CountsParams{OwnerID: platformdb.UUID(owner), BatchID: platformdb.UUID(id)}))
}
func (s *Store) DeliveryPhase(ctx context.Context, owner, batch string, revision int64) (string, error) {
	phase, err := s.q.DeliveryPhase(ctx, dbgen.DeliveryPhaseParams{OwnerID: platformdb.UUID(owner), BatchID: platformdb.UUID(batch), Revision: revision})
	if errors.Is(err, pgx.ErrNoRows) {
		return "SOURCE_UNAVAILABLE", nil
	}
	return phase, err
}
func (s *Store) Rows(ctx context.Context, owner, batch string, after, limit int, status string) ([]imports.Row, error) {
	return many[imports.Row](s.q.Rows(ctx, dbgen.RowsParams{
		OwnerID: platformdb.UUID(owner), BatchID: platformdb.UUID(batch), AfterNo: int32(after), MaxRows: int32(limit), Filter: status,
	}))
}

type entry struct {
	Group int         `json:"grp"`
	Item  imports.Row `json:"item"`
}

func (s *Store) SaveRows(ctx context.Context, b imports.Batch, rows []imports.Row) error {
	for len(rows) > 0 {
		n := min(len(rows), 250)
		entries := make([]entry, n)
		for i, r := range rows[:n] {
			entries[i] = entry{Group: imports.Group(b, r), Item: r}
		}
		raw, err := json.Marshal(entries)
		if err != nil {
			return err
		}
		count, err := s.q.SaveRows(ctx, dbgen.SaveRowsParams{OwnerID: platformdb.UUID(b.OwnerID), BatchID: platformdb.UUID(b.ID), RowsJson: raw})
		if err != nil {
			return dbError(err)
		}
		if count != int64(n) {
			return daily.ErrConflict
		}
		rows = rows[n:]
	}
	return nil
}

func (s *Store) NextGroup(ctx context.Context, owner, batch string) ([]imports.Row, error) {
	return many[imports.Row](s.q.NextGroup(ctx, dbgen.NextGroupParams{OwnerID: platformdb.UUID(owner), BatchID: platformdb.UUID(batch)}))
}
func (s *Store) RecordFact(ctx context.Context, b imports.Batch, r imports.Row) error {
	return affected(s.q.RecordFact(ctx, dbgen.RecordFactParams{
		OwnerID: platformdb.UUID(b.OwnerID), BatchID: platformdb.UUID(b.ID), LineNo: int32(r.Original.Number), FactID: platformdb.UUID(r.FactID),
	}))
}
func (s *Store) Enqueue(ctx context.Context, b imports.Batch, kind, request string) error {
	return s.q.Enqueue(ctx, dbgen.EnqueueParams{
		OwnerID: platformdb.UUID(b.OwnerID), BatchID: platformdb.UUID(b.ID), EventType: kind, Revision: b.Revision, CorrelationID: platformdb.UUID(request),
	})
}
func (s *Store) Processable(ctx context.Context, e async.Event) (bool, error) {
	return s.q.Processable(ctx, dbgen.ProcessableParams{
		OwnerID: platformdb.UUID(e.OwnerID), BatchID: platformdb.UUID(e.AggregateID), EventID: platformdb.UUID(e.ID), EventType: e.Type,
		CorrelationID: platformdb.UUID(e.CorrelationID), OccurredAt: pgtype.Timestamptz{Time: e.OccurredAt, Valid: true}, Revision: e.Data.Revision,
	})
}
func (s *Store) Remember(ctx context.Context, e async.Event) error {
	return s.q.Remember(ctx, dbgen.RememberParams{OwnerID: platformdb.UUID(e.OwnerID), EventID: platformdb.UUID(e.ID)})
}

func DataPresent(ctx context.Context, pool *pgxpool.Pool, owner string) (bool, error) {
	return dbgen.New(pool).DataPresent(ctx, platformdb.UUID(owner))
}
