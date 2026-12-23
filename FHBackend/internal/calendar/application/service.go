package application

import (
	"context"
	"time"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
)

type Store interface {
	LockRule(ctx context.Context, owner, id string) error
	Rule(ctx context.Context, owner, id string) (Rule, error)
	Rules(ctx context.Context, owner string, f Filter) ([]Rule, error)
	SaveRule(ctx context.Context, owner string, r Rule) error
	AddDates(ctx context.Context, owner string, r Rule, dates []string) error
	Schedules(ctx context.Context, owner string) ([]ScheduleRow, error)
	EmitDue(ctx context.Context, owner string, at time.Time) error
	Read(ctx context.Context, owner, id string, at time.Time, lock bool) (Occurrence, error)
	List(ctx context.Context, owner string, f Filter, at time.Time) ([]Occurrence, error)
	Attach(ctx context.Context, owner, id, operationID, correlationID string) error
	Detach(ctx context.Context, owner, id, operationID string, at time.Time) (Occurrence, error)
	Adjust(ctx context.Context, owner, id string, amount money.Money) error
	Skip(ctx context.Context, owner, id string) error
}

type Ports struct {
	Calendar Store
	Finance  daily.Ports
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
		result, err = fn(ctx, session{actor, ports.Calendar})
		return struct{}{}, err
	})
	if err != nil {
		return zero, err
	}
	return result, nil
}

func mutate[T any](ctx context.Context, s *Service, p identity.Principal, meta daily.Metadata, scope, id string, input any, fn action[T]) (T, error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (T, error) {
		payload := struct {
			ID    string
			Input any
		}{id, input}
		return daily.Execute(ctx, u.Session, meta, "calendar."+scope, payload, func(ctx context.Context, command daily.Session) (T, error) {
			return fn(ctx, session{command, u.store})
		})
	})
}
