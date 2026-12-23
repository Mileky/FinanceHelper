package budgets

import (
	"context"
	"strconv"
	"time"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

type Store interface {
	LockMonth(ctx context.Context, owner, month string) error
	Current(ctx context.Context, owner, month string) (State, error)
	Append(ctx context.Context, owner string, v Version) error
	History(ctx context.Context, owner, month string, before int64, limit int) ([]Version, error)
	Spend(ctx context.Context, owner, month string) (Actuals, error)
	SyncThresholds(ctx context.Context, ref MonthRef, revision int64, levels map[string]string, at time.Time) error
}

type Ports struct {
	Budgets Store
	Finance daily.Ports
	Plans   PlanRecalculator
}

type PlanRecalculator interface {
	LockOwner(ctx context.Context, owner string) error
	Recalculate(ctx context.Context, command daily.Session, month string) ([]PlanRecalculation, error)
}

type Work interface {
	WithinIdempotent(context.Context, func(context.Context, Ports) (struct{}, error)) (struct{}, error)
}

type Service struct {
	work      Work
	forecasts Forecasts
}

func New(work Work, forecasts Forecasts) *Service {
	return &Service{work: work, forecasts: forecasts}
}

type session struct {
	daily.Session
	store Store
	plans PlanRecalculator
}

func within[T any](ctx context.Context, s *Service, actor identity.Principal, month string, fn func(context.Context, session) (T, error)) (T, error) {
	return withinBudget(ctx, s, actor, month, false, fn)
}

func withinBudget[T any](ctx context.Context, s *Service, actor identity.Principal, month string, confirm bool, fn func(context.Context, session) (T, error)) (T, error) {
	var zero, result T
	if t, err := time.Parse("2006-01", month); err != nil || t.Year() < 1 {
		return zero, validation.Field(daily.ErrInvalid, "month", validation.InvalidMonth)
	}
	_, err := s.work.WithinIdempotent(ctx, func(ctx context.Context, ports Ports) (struct{}, error) {
		if confirm {
			if err := ports.Plans.LockOwner(ctx, actor.UserID); err != nil {
				return struct{}{}, err
			}
		}
		user, err := daily.Authorize(ctx, ports.Finance, actor)
		if err != nil {
			return struct{}{}, err
		}
		result, err = fn(ctx, session{user, ports.Budgets, ports.Plans})
		return struct{}{}, err
	})
	if err != nil {
		return zero, err
	}
	return result, nil
}

func current(ctx context.Context, store Store, owner, month string) (State, error) {
	if err := store.LockMonth(ctx, owner, month); err != nil {
		return State{}, err
	}
	return store.Current(ctx, owner, month)
}

func (s *Service) Summary(ctx context.Context, p identity.Principal, month string) (Summary, error) {
	return within(ctx, s, p, month, func(ctx context.Context, u session) (Summary, error) {
		state, err := current(ctx, u.store, u.Owner, month)
		if err != nil {
			return Summary{}, err
		}
		fact, err := u.store.Spend(ctx, u.Owner, month)
		if err != nil {
			return Summary{}, err
		}
		return buildSummary(month, state, fact, u.At)
	})
}

func (s *Service) History(ctx context.Context, p identity.Principal, month string, f daily.Filter) (daily.Page[Version], error) {
	var empty daily.Page[Version]
	n, err := f.PageSize()
	if err != nil {
		return empty, err
	}
	var before int64
	if f.Cursor != "" {
		before, err = strconv.ParseInt(f.Cursor, 10, 64)
		if err != nil || before < 1 || strconv.FormatInt(before, 10) != f.Cursor {
			return empty, validation.Field(daily.ErrInvalid, "cursor", validation.InvalidFormat)
		}
	}
	return within(ctx, s, p, month, func(ctx context.Context, u session) (daily.Page[Version], error) {
		rows, err := u.store.History(ctx, u.Owner, month, before, n+1)
		if err != nil {
			return empty, err
		}
		page := daily.Page[Version]{Items: rows}
		if page.Items == nil {
			page.Items = []Version{}
		}
		if len(rows) > n {
			page.Items = rows[:n]
			page.Pagination = daily.Pagination{HasMore: true, NextCursor: strconv.FormatInt(rows[n-1].Revision, 10)}
		}
		for i, v := range page.Items {
			page.Items[i].Warnings = planWarnings(v)
		}
		return page, nil
	})
}
