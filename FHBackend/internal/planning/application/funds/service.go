package funds

import (
	"context"
	"strconv"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

type Store interface {
	Lock(ctx context.Context, owner string) error
	Read(ctx context.Context, owner, asOf string) (State, error)
	InsertGoal(ctx context.Context, owner string, g Goal) error
	UpdateGoal(ctx context.Context, owner string, g Goal) error
	SaveReserve(ctx context.Context, owner string, r Reserve) error
	Allocate(ctx context.Context, owner, goalID, accountID string, amount money.Money) error
	Release(ctx context.Context, owner, goalID string) error
	Revisions(ctx context.Context, owner, id string, before int64, limit int) ([]Revision, error)
}

type Ports struct {
	Funds   Store
	Finance daily.Ports
}

type Work interface {
	WithinIdempotent(context.Context, func(context.Context, Ports) (struct{}, error)) (struct{}, error)
}

type Service struct{ work Work }

func New(work Work) *Service { return &Service{work: work} }

type session struct {
	daily.Session
	store Store
}

type action[T any] func(context.Context, session) (T, error)

func within[T any](ctx context.Context, s *Service, p identity.Principal, fn action[T]) (T, error) {
	var result, zero T
	_, err := s.work.WithinIdempotent(ctx, func(ctx context.Context, ports Ports) (struct{}, error) {
		actor, err := daily.Authorize(ctx, ports.Finance, p)
		if err != nil {
			return struct{}{}, err
		}
		result, err = fn(ctx, session{actor, ports.Funds})
		return struct{}{}, err
	})
	if err != nil {
		return zero, err
	}
	return result, nil
}

func mutate[T any](ctx context.Context, s *Service, p identity.Principal, m daily.Metadata, scope, id string, input any, accounts []string, fn action[T]) (T, error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (T, error) {
		payload := struct {
			ID    string
			Input any
		}{id, input}
		return daily.Execute(ctx, u.Session, m, "funds."+scope, payload, func(ctx context.Context, command daily.Session) (T, error) {
			var zero T
			if len(accounts) > 0 {
				locked, err := command.Accounts.LockAccounts(ctx, command.Owner, accounts)
				if err != nil {
					return zero, err
				}
				for _, a := range locked {
					if a.Archived {
						return zero, daily.ErrArchived
					}
				}
			}
			if err := u.store.Lock(ctx, u.Owner); err != nil {
				return zero, err
			}
			return fn(ctx, session{command, u.store})
		})
	})
}

func (u session) goal(ctx context.Context, id string) (Goal, error) {
	state, err := u.store.Read(ctx, u.Owner, u.Today)
	if err != nil {
		return Goal{}, err
	}
	for _, g := range state.Goals {
		if g.ID == id {
			return g, nil
		}
	}
	return Goal{}, daily.ErrNotFound
}

func (s *Service) Get(ctx context.Context, p identity.Principal, id string) (Goal, error) {
	if !ledger.ValidID(id) {
		return Goal{}, validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (Goal, error) { return u.goal(ctx, id) })
}

func (s *Service) List(ctx context.Context, p identity.Principal, f daily.Filter) (daily.Page[Goal], error) {
	size, err := f.PageSize()
	if err != nil {
		return daily.Page[Goal]{}, validation.Field(err, "limit", validation.OutOfRange)
	}
	if f.Cursor != "" && !ledger.ValidID(f.Cursor) {
		return daily.Page[Goal]{}, validation.Field(daily.ErrInvalid, "cursor", validation.InvalidFormat)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (daily.Page[Goal], error) {
		out := daily.Page[Goal]{Items: []Goal{}}
		state, err := u.store.Read(ctx, u.Owner, u.Today)
		if err != nil {
			return out, err
		}
		for _, g := range state.Goals {
			if g.ID <= f.Cursor || g.Status == Archived && !f.IncludeArchived {
				continue
			}
			if len(out.Items) == size {
				out.Pagination = daily.Pagination{HasMore: true, NextCursor: out.Items[size-1].ID}
				break
			}
			out.Items = append(out.Items, g)
		}
		return out, nil
	})
}

func (s *Service) History(ctx context.Context, p identity.Principal, id string, f daily.Filter) (daily.Page[Revision], error) {
	size, err := f.PageSize()
	if err != nil {
		return daily.Page[Revision]{}, validation.Field(err, "limit", validation.OutOfRange)
	}
	if !ledger.ValidID(id) {
		return daily.Page[Revision]{}, validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	}
	var before int64
	if f.Cursor != "" {
		before, err = strconv.ParseInt(f.Cursor, 10, 64)
		if err != nil || before < 1 || strconv.FormatInt(before, 10) != f.Cursor {
			return daily.Page[Revision]{}, validation.Field(daily.ErrInvalid, "cursor", validation.InvalidFormat)
		}
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (daily.Page[Revision], error) {
		rows, err := u.store.Revisions(ctx, u.Owner, id, before, size+1)
		if err != nil {
			return daily.Page[Revision]{}, err
		}
		if len(rows) == 0 && before == 0 {
			return daily.Page[Revision]{}, daily.ErrNotFound
		}
		out := daily.Page[Revision]{Items: rows}
		if len(rows) > size {
			out.Items = rows[:size]
			out.Pagination = daily.Pagination{HasMore: true, NextCursor: strconv.FormatInt(rows[size-1].Revision, 10)}
		}
		return out, nil
	})
}
