package application

import (
	"context"
	"slices"
	"time"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func (f *Filter) validate(rules bool) error {
	limit, err := (daily.Filter{Limit: f.Limit}).PageSize()
	if err != nil {
		return validation.Field(err, "limit", validation.OutOfRange)
	}
	if !slices.Contains([]string{"", daily.Income, daily.Expense}, f.Direction) {
		return validation.Field(daily.ErrInvalid, "direction", validation.Invalid)
	}
	f.Limit = limit
	if rules {
		if f.Cursor != "" && !ledger.ValidID(f.Cursor) {
			return validation.Field(daily.ErrInvalid, "cursor", validation.InvalidFormat)
		}
		if !slices.Contains([]string{"", "ACTIVE", "PAUSED", "CANCELLED"}, f.Status) {
			return validation.Field(daily.ErrInvalid, "status", validation.Invalid)
		}
		if f.From != "" || f.To != "" || f.Kind != "" || f.AccountID != "" || f.DebtID != "" || f.GoalID != "" || f.RecurrenceID != "" {
			return daily.ErrInvalid
		}
		return nil
	}
	switch {
	case !slices.Contains([]string{"", "RECURRING", "DEBT", "GOAL", "SAVINGS", "FORECAST"}, f.Kind):
		return validation.Field(daily.ErrInvalid, "kind", validation.Invalid)
	case !slices.Contains([]string{"", "UPCOMING", "PARTIALLY_PAID", "PAID", "OVERDUE", "SKIPPED", "CANCELLED"}, f.Status):
		return validation.Field(daily.ErrInvalid, "status", validation.Invalid)
	case !ledger.ValidDate(f.From):
		return validation.Field(daily.ErrInvalid, "from", validation.InvalidDate)
	case !ledger.ValidDate(f.To):
		return validation.Field(daily.ErrInvalid, "to", validation.InvalidDate)
	}
	start, _ := time.Parse(time.DateOnly, f.From)
	end, _ := time.Parse(time.DateOnly, f.To)
	if f.To < f.From || end.After(start.AddDate(0, 0, 365)) {
		return validation.Field(daily.ErrInvalid, "to", validation.OutOfRange)
	}
	for _, ref := range []struct{ field, id string }{
		{"account_id", f.AccountID}, {"recurrence_id", f.RecurrenceID}, {"debt_id", f.DebtID}, {"goal_id", f.GoalID},
	} {
		if ref.id != "" && !ledger.ValidID(ref.id) {
			return validation.Field(daily.ErrInvalid, ref.field, validation.InvalidID)
		}
	}
	if f.Cursor != "" {
		date, _, ok := daily.ParseCursor(f.Cursor)
		if !ok || date < f.From || date > f.To {
			return validation.Field(daily.ErrInvalid, "cursor", validation.InvalidFormat)
		}
	}
	return nil
}

func page[T any](rows []T, limit int, cursor func(T) string) daily.Page[T] {
	if rows == nil {
		rows = []T{}
	}
	result := daily.Page[T]{Items: rows}
	if len(rows) > limit {
		result.Items = rows[:limit]
		result.Pagination = daily.Pagination{HasMore: true, NextCursor: cursor(rows[limit-1])}
	}
	return result
}

func (s *Service) Rules(ctx context.Context, p identity.Principal, f Filter) (daily.Page[Rule], error) {
	if err := f.validate(true); err != nil {
		return daily.Page[Rule]{}, err
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (daily.Page[Rule], error) {
		rows, err := u.store.Rules(ctx, u.Owner, f)
		if err != nil {
			return daily.Page[Rule]{}, err
		}
		return page(rows, f.Limit, func(r Rule) string { return r.ID }), nil
	})
}

func (s *Service) Rule(ctx context.Context, p identity.Principal, id string) (Rule, error) {
	if !ledger.ValidID(id) {
		return Rule{}, validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (Rule, error) {
		return u.store.Rule(ctx, u.Owner, id)
	})
}

func (s *Service) List(ctx context.Context, p identity.Principal, f Filter) (daily.Page[Occurrence], error) {
	if err := f.validate(false); err != nil {
		return daily.Page[Occurrence]{}, err
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (daily.Page[Occurrence], error) {
		rows, err := u.store.List(ctx, u.Owner, f, u.At)
		if err != nil {
			return daily.Page[Occurrence]{}, err
		}
		return page(rows, f.Limit, func(o Occurrence) string {
			date, _ := time.Parse(time.DateOnly, o.DueDate)
			return daily.Cursor(date, o.ID)
		}), nil
	})
}

func (s *Service) Occurrence(ctx context.Context, p identity.Principal, id string) (Occurrence, error) {
	if !ledger.ValidID(id) {
		return Occurrence{}, validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (Occurrence, error) {
		return u.store.Read(ctx, u.Owner, id, u.At, false)
	})
}
