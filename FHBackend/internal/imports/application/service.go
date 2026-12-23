package imports

import (
	"context"
	"slices"
	"strconv"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/imports/domain/statement"
	"FinanceHelperBackend/internal/platform/validation"
)

type session struct {
	daily.Session
	store Store
	debts debts.Store
}
type action[T any] func(context.Context, session) (T, error)

func within[T any](ctx context.Context, s *Service, p identity.Principal, fn action[T]) (T, error) {
	var zero, out T
	if !ledger.ValidID(p.UserID) || !ledger.ValidID(p.SessionID) {
		return zero, daily.ErrUnauthorized
	}
	_, err := s.work.WithinIdempotent(ctx, func(ctx context.Context, ports Ports) (struct{}, error) {
		if err := ports.Store.LockOwner(ctx, p.UserID); err != nil {
			return struct{}{}, err
		}
		actor, err := daily.Authorize(ctx, ports.Finance, p)
		if err != nil {
			return struct{}{}, err
		}
		out, err = fn(ctx, session{actor, ports.Store, ports.Debts})
		return struct{}{}, err
	})
	if err != nil {
		return zero, err
	}
	return out, nil
}

func mutate[T any](ctx context.Context, s *Service, p identity.Principal, m daily.Metadata,
	scope, id string, in any, fn action[T]) (T, error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (T, error) {
		payload := struct {
			ID    string
			Input any
		}{id, in}
		return daily.Execute(ctx, u.Session, m, "imports."+scope, payload, func(ctx context.Context, c daily.Session) (T, error) {
			return fn(ctx, session{c, u.store, u.debts})
		})
	})
}

func page[T any](items []T, n int, key func(T) string) daily.Page[T] {
	out := daily.Page[T]{Items: items}
	if len(items) > n {
		out.Items = items[:n]
		out.Pagination = daily.Pagination{HasMore: true, NextCursor: key(items[n-1])}
	}
	return out
}

func (u session) progress(ctx context.Context, b *Batch) error {
	if b.Status != Processing {
		return nil
	}
	counts, err := u.store.Counts(ctx, u.Owner, b.ID)
	if err != nil {
		return err
	}
	phase, err := u.store.DeliveryPhase(ctx, u.Owner, b.ID, b.Revision)
	if err != nil {
		return err
	}
	b.Counts = counts
	switch phase {
	case "WAITING", "RUNNING":
		b.Delivery = &Delivery{State: phase}
	case "DEAD_LETTERED", "PUBLISH_FAILED":
		b.Delivery = &Delivery{State: "STOPPED", Reason: phase}
	default:
		b.Delivery = &Delivery{State: "STOPPED", Reason: "SOURCE_UNAVAILABLE"}
	}
	return nil
}

func (s *Service) Batch(ctx context.Context, p identity.Principal, id string) (Batch, error) {
	if !ledger.ValidID(id) {
		return Batch{}, validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (Batch, error) {
		b, err := u.store.Batch(ctx, u.Owner, id)
		if err != nil {
			return Batch{}, err
		}
		if b.Status == Preview {
			rows, err := u.all(ctx, b)
			if err != nil {
				return Batch{}, err
			}
			next, err := u.estimate(ctx, b, rows)
			if err != nil {
				return Batch{}, err
			}
			b.PreviewChanged = b.Preview != nil && next.Token != b.Preview.Token
			b.Preview = next
		}
		err = u.progress(ctx, &b)
		return b, err
	})
}

func validateRevision(id string, revision int64) error {
	if !ledger.ValidID(id) {
		return validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	}
	if revision < 1 {
		return validation.Field(daily.ErrInvalid, "expected_revision", validation.Positive)
	}
	return nil
}

func (s *Service) Batches(ctx context.Context, p identity.Principal, f daily.Filter) (daily.Page[Batch], error) {
	n, err := f.PageSize()
	if err != nil {
		return daily.Page[Batch]{}, err
	}
	if f.Cursor != "" && !ledger.ValidID(f.Cursor) {
		return daily.Page[Batch]{}, validation.Field(daily.ErrInvalid, "cursor", validation.Invalid)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (daily.Page[Batch], error) {
		list, err := u.store.Batches(ctx, u.Owner, f.Cursor, n+1)
		if err != nil {
			return daily.Page[Batch]{}, err
		}
		out := page(list, n, func(v Batch) string { return v.ID })
		for i := range out.Items {
			if err := u.progress(ctx, &out.Items[i]); err != nil {
				return daily.Page[Batch]{}, err
			}
		}
		return out, nil
	})
}

func (s *Service) Rows(ctx context.Context, p identity.Principal, id string, f daily.Filter, transferFor int) (daily.Page[Row], error) {
	n, err := f.PageSize()
	if err != nil {
		return daily.Page[Row]{}, err
	}
	if !ledger.ValidID(id) {
		return daily.Page[Row]{}, validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	}
	after := 0
	if f.Cursor != "" {
		after, err = strconv.Atoi(f.Cursor)
		if err != nil || after < 1 || after > 1<<31-1 {
			return daily.Page[Row]{}, validation.Field(daily.ErrInvalid, "cursor", validation.Invalid)
		}
	}
	switch f.Kind {
	case "", Ready, Review, Queued, Failed, Created, Linked, Skipped:
	default:
		return daily.Page[Row]{}, validation.Field(daily.ErrInvalid, "status", validation.Invalid)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (daily.Page[Row], error) {
		b, err := u.store.Batch(ctx, u.Owner, id)
		if err != nil {
			return daily.Page[Row]{}, err
		}
		if transferFor > 0 {
			return u.transferRows(ctx, b, transferFor, after, n, f.Kind)
		}
		rows, err := u.store.Rows(ctx, u.Owner, id, after, n+1, f.Kind)
		if err != nil {
			return daily.Page[Row]{}, err
		}
		out := page(rows, n, rowKey)
		if slices.ContainsFunc(out.Items, transferRelated) {
			all, err := u.all(ctx, b)
			if err != nil {
				return daily.Page[Row]{}, err
			}
			if err := u.describeTransfers(ctx, b, all, out.Items, 0); err != nil {
				return daily.Page[Row]{}, err
			}
		}
		return out, nil
	})
}

func (u session) all(ctx context.Context, b Batch) ([]Row, error) {
	return u.store.Rows(ctx, u.Owner, b.ID, 0, statement.MaxRows, "")
}
func (u session) save(ctx context.Context, b Batch, changed []Row) (Batch, error) {
	if err := u.store.SaveRows(ctx, b, changed); err != nil {
		return Batch{}, err
	}
	counts, err := u.store.Counts(ctx, u.Owner, b.ID)
	if err != nil {
		return Batch{}, err
	}
	b.Counts = counts
	b.Revision++
	return b, u.store.SaveBatch(ctx, b)
}
