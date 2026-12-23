package plandb

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/planning/infrastructure/postgres/plans/internal/dbgen"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

type Store struct {
	q  *dbgen.Queries
	tx pgx.Tx
}

var _ plans.Store = (*Store)(nil)

func New(tx pgx.Tx) *Store { return &Store{q: dbgen.New(tx), tx: tx} }

func optional(id pgtype.UUID) string {
	if !id.Valid {
		return ""
	}
	return id.String()
}

func timestamp(t time.Time) pgtype.Timestamptz { return pgtype.Timestamptz{Time: t, Valid: true} }

func dbError(err error) error {
	if errors.Is(err, pgx.ErrNoRows) {
		return daily.ErrNotFound
	}
	if e, ok := errors.AsType[*pgconn.PgError](err); ok && e.Code == "23505" {
		return daily.ErrConflict
	}
	return err
}

func (s *Store) LockOwner(ctx context.Context, owner string) error {
	return s.q.LockPlanOwner(ctx, platformdb.EntityID(owner))
}

func (s *Store) LatestPlan(ctx context.Context, owner string) (plans.Version, error) {
	raw, err := s.q.LatestPlan(ctx, platformdb.EntityID(owner))
	if err != nil {
		return plans.Version{}, dbError(err)
	}
	var v plans.Version
	err = json.Unmarshal(raw, &v)
	return v, err
}

func (s *Store) ApprovedRevision(ctx context.Context, owner string) (int64, error) {
	return s.q.ApprovedRevision(ctx, platformdb.EntityID(owner))
}

func (s *Store) Append(ctx context.Context, owner string, v plans.Version, correlation string) error {
	raw, err := json.Marshal(v)
	if err != nil {
		return err
	}
	n, err := s.q.AppendPlan(ctx, dbgen.AppendPlanParams{OwnerID: platformdb.EntityID(owner), Details: raw})
	if err != nil {
		return dbError(err)
	}
	if n != 1 {
		return daily.ErrConflict
	}
	if v.Status != plans.Approved {
		return nil
	}
	return s.q.EmitApproval(ctx, dbgen.EmitApprovalParams{
		OwnerID: platformdb.EntityID(owner), PlanID: platformdb.EntityID(v.ID), Revision: v.Revision, CorrelationID: platformdb.EntityID(correlation),
	})
}

func (s *Store) Get(ctx context.Context, owner, id string) (plans.Version, error) {
	var v plans.Version
	raw, err := s.q.FindPlan(ctx, dbgen.FindPlanParams{OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(id)})
	if err != nil {
		return v, dbError(err)
	}
	err = json.Unmarshal(raw, &v)
	return v, err
}

func (s *Store) List(ctx context.Context, owner string, scenario bool, f daily.Filter) ([]plans.Version, error) {
	n, err := f.PageSize()
	if err != nil {
		return nil, err
	}
	rows, err := s.q.Plans(ctx, dbgen.PlansParams{
		OwnerID: platformdb.EntityID(owner), Scenario: scenario, CursorID: platformdb.EntityID(f.Cursor), MaxRows: int32(n + 1),
	})
	if err != nil {
		return nil, err
	}
	items := make([]plans.Version, len(rows))
	for i, row := range rows {
		if err := json.Unmarshal(row, &items[i]); err != nil {
			return nil, err
		}
	}
	return items, nil
}

func (s *Store) AddAdvice(ctx context.Context, owner string, r plans.Recommendation, key [32]byte) error {
	raw, err := json.Marshal(r)
	if err != nil {
		return err
	}
	n, err := s.q.AddAdvice(ctx, dbgen.AddAdviceParams{
		OwnerID: platformdb.EntityID(owner), PlanID: platformdb.EntityID(r.PlanID), Fingerprint: key[:], Details: raw, CreatedAt: timestamp(r.CreatedAt),
	})
	if err != nil {
		return dbError(err)
	}
	if n != 1 {
		return daily.ErrConflict
	}
	return nil
}

func (s *Store) Advice(ctx context.Context, owner, id string, f daily.Filter) ([]plans.Recommendation, error) {
	n, err := f.PageSize()
	if err != nil {
		return nil, err
	}
	rows, err := s.q.Advice(ctx, dbgen.AdviceParams{
		OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(id), CursorID: platformdb.EntityID(f.Cursor), MaxRows: int32(n + 1),
	})
	if err != nil {
		return nil, err
	}
	items := make([]plans.Recommendation, len(rows))
	for i, row := range rows {
		r := &items[i]
		if err := json.Unmarshal(row.Details, r); err != nil {
			return nil, err
		}
		r.ID = row.ID.String()
		if !row.Status.Valid {
			r.EffectivePlanID = row.BoundPlanID.String()
		}
		if row.Status.Valid {
			r.Status = row.Status.String
			r.ProposalID = optional(row.ProposalID)
			r.Revision++
			r.DecidedAt = &row.DecidedAt.Time
		}
	}
	return items, nil
}

func (s *Store) Decide(ctx context.Context, owner string, r plans.Recommendation) error {
	return dbError(s.q.Decide(ctx, dbgen.DecideParams{
		OwnerID: platformdb.EntityID(owner), RecommendationID: platformdb.EntityID(r.ID), Status: r.Status,
		ProposalID: platformdb.EntityID(r.ProposalID), DecidedAt: timestamp(*r.DecidedAt),
	}))
}

func DataPresent(ctx context.Context, pool *pgxpool.Pool, owner string) (bool, error) {
	id := platformdb.EntityID(owner)
	if !id.Valid {
		return false, daily.ErrInvalid
	}
	return dbgen.New(pool).PlanDataPresent(ctx, id)
}
