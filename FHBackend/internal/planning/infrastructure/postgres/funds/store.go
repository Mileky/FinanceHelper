package fundsdb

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
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/finance/infrastructure/postgres"
	"FinanceHelperBackend/internal/planning/application/funds"
	"FinanceHelperBackend/internal/planning/infrastructure/postgres/funds/internal/dbgen"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

type Store struct{ q *dbgen.Queries }

var _ funds.Store = (*Store)(nil)

func New(tx pgx.Tx) *Store { return &Store{q: dbgen.New(tx)} }

func date(s string) pgtype.Date {
	t, err := time.Parse(time.DateOnly, s)
	return pgtype.Date{Time: t, Valid: err == nil}
}

func dbError(err error) error {
	if e, ok := errors.AsType[*pgconn.PgError](err); ok {
		switch e.Code {
		case "23503":
			return daily.ErrNotFound
		case "23514", "23505":
			return daily.ErrConflict
		case "22003":
			return money.ErrRange
		}
	}
	return err
}

func updated(n int64, err error) error {
	if err != nil {
		return dbError(err)
	}
	if n != 1 {
		return daily.ErrConflict
	}
	return nil
}

func (s *Store) Lock(ctx context.Context, owner string) error {
	return s.q.LockFunds(ctx, platformdb.UUID(owner))
}

func (s *Store) Read(ctx context.Context, owner, asOf string) (funds.State, error) {
	if !ledger.ValidID(owner) || !ledger.ValidDate(asOf) {
		return funds.State{}, daily.ErrInvalid
	}
	row, err := s.q.ReadFunds(ctx, dbgen.ReadFundsParams{OwnerID: platformdb.UUID(owner), AsOf: date(asOf)})
	if err != nil {
		return funds.State{}, dbError(err)
	}
	monthly, err := postgres.MoneyFromNumeric(row.MonthlyBasis)
	if err != nil {
		return funds.State{}, err
	}
	positive, err := postgres.MoneyFromNumeric(row.PositiveBalances)
	if err != nil {
		return funds.State{}, err
	}
	var goals []funds.Goal
	r := funds.Reserve{MonthsTarget: 4, Priority: 1, Allocations: []funds.Allocation{}}
	var allocations []struct {
		funds.Allocation
		GoalID string `json:"goal_id"`
	}
	if err := json.Unmarshal(row.Goals, &goals); err != nil {
		return funds.State{}, err
	}
	if err := json.Unmarshal(row.Reserve, &r); err != nil {
		return funds.State{}, err
	}
	if err := json.Unmarshal(row.Allocations, &allocations); err != nil {
		return funds.State{}, err
	}
	byID := map[string]*[]funds.Allocation{"": &r.Allocations}
	for i := range goals {
		goals[i].Allocations = []funds.Allocation{}
		byID[goals[i].ID] = &goals[i].Allocations
	}
	for _, a := range allocations {
		rows := byID[a.GoalID]
		if rows == nil {
			return funds.State{}, daily.ErrConflict
		}
		*rows = append(*rows, a.Allocation)
	}
	return funds.Project(goals, r, monthly, positive, asOf)
}

func (s *Store) InsertGoal(ctx context.Context, owner string, g funds.Goal) error {
	return dbError(s.q.InsertGoal(ctx, dbgen.InsertGoalParams{
		OwnerID: platformdb.UUID(owner), ID: platformdb.UUID(g.ID), Name: g.Name, TargetAmount: postgres.MoneyToNumeric(g.TargetAmount),
		TargetDate: date(g.TargetDate), Priority: int32(g.Priority),
	}))
}

func (s *Store) UpdateGoal(ctx context.Context, owner string, g funds.Goal) error {
	return updated(s.q.UpdateGoal(ctx, dbgen.UpdateGoalParams{
		OwnerID: platformdb.UUID(owner), ID: platformdb.UUID(g.ID), Name: g.Name, TargetAmount: postgres.MoneyToNumeric(g.TargetAmount),
		TargetDate: date(g.TargetDate), Priority: int32(g.Priority), ExpectedRevision: g.Revision, Status: g.Status,
	}))
}

func (s *Store) SaveReserve(ctx context.Context, owner string, r funds.Reserve) error {
	params := dbgen.SaveReserveParams{OwnerID: platformdb.UUID(owner), Enabled: r.Enabled, Priority: int32(r.Priority), MonthsTarget: int32(r.MonthsTarget), ExpectedRevision: r.Revision}
	if r.Basis == funds.Manual {
		params.EssentialMonthly = postgres.MoneyToNumeric(r.EssentialMonthly)
	}
	if r.CustomTargetAmount != nil {
		params.CustomTargetAmount = postgres.MoneyToNumeric(*r.CustomTargetAmount)
	}
	return updated(s.q.SaveReserve(ctx, params))
}

func (s *Store) Allocate(ctx context.Context, owner, goalID, accountID string, amount money.Money) error {
	if goalID != "" && !ledger.ValidID(goalID) {
		return daily.ErrInvalid
	}
	return dbError(s.q.SetAllocation(ctx, dbgen.SetAllocationParams{
		OwnerID: platformdb.UUID(owner), GoalID: platformdb.UUID(goalID), FinancialAccountID: platformdb.UUID(accountID), AllocatedAmount: postgres.MoneyToNumeric(amount),
	}))
}

func (s *Store) Release(ctx context.Context, owner, goalID string) error {
	if goalID != "" && !ledger.ValidID(goalID) {
		return daily.ErrInvalid
	}
	return dbError(s.q.ReleaseDestination(ctx, dbgen.ReleaseDestinationParams{OwnerID: platformdb.UUID(owner), GoalID: platformdb.UUID(goalID)}))
}

func (s *Store) Revisions(ctx context.Context, owner, id string, before int64, limit int) ([]funds.Revision, error) {
	rows, err := s.q.AllocationRevisions(ctx, dbgen.AllocationRevisionsParams{OwnerID: platformdb.UUID(owner), ID: platformdb.UUID(id), StartRevision: before, MaxCount: int32(limit)})
	if err != nil {
		return nil, dbError(err)
	}
	if len(rows) == 0 && before != 0 {
		exists, err := s.q.AllocationExists(ctx, dbgen.AllocationExistsParams{OwnerID: platformdb.UUID(owner), ID: platformdb.UUID(id)})
		if err != nil {
			return nil, dbError(err)
		}
		if !exists {
			return nil, daily.ErrNotFound
		}
	}
	out := make([]funds.Revision, len(rows))
	for i, r := range rows {
		v := funds.Revision{Revision: r.Revision, Reason: r.Reason, ChangedAt: r.ChangedAt.Time.UTC()}
		v.Before, err = postgres.MoneyFromNumeric(r.BeforeAmount)
		if err != nil {
			return nil, err
		}
		v.After, err = postgres.MoneyFromNumeric(r.AfterAmount)
		if err != nil {
			return nil, err
		}
		out[i] = v
	}
	return out, nil
}

func DataPresent(ctx context.Context, pool *pgxpool.Pool, owner string) (bool, error) {
	if !ledger.ValidID(owner) {
		return false, daily.ErrInvalid
	}
	return dbgen.New(pool).FundDataPresent(ctx, platformdb.UUID(owner))
}
