package application

import (
	"context"
	"errors"
	"time"

	"FinanceHelperBackend/internal/calendar/domain"
	"FinanceHelperBackend/internal/finance/application/daily"
)

func horizon(today string) string {
	t, _ := time.Parse(time.DateOnly, today)
	if t.Year() == 9999 {
		return "9999-12-31"
	}
	last := time.Date(t.Year()+1, t.Month()+1, 0, 0, 0, 0, 0, time.UTC)
	return time.Date(last.Year(), last.Month(), min(t.Day(), last.Day()), 0, 0, 0, 0, time.UTC).Format(time.DateOnly)
}

func materialize(ctx context.Context, store Store, owner string, r Rule, through, today string) error {
	if r.Status != "ACTIVE" {
		return nil
	}
	end := max(horizon(today), r.StartDate)
	if through >= end {
		return nil
	}
	from := max(r.StartDate, r.EffectiveFrom)
	if through != "" {
		last, err := time.Parse(time.DateOnly, through)
		if err != nil {
			return err
		}
		from = max(from, last.AddDate(0, 0, 1).Format(time.DateOnly))
	}
	return addRange(ctx, store, owner, r, from, end)
}

func addRange(ctx context.Context, store Store, owner string, r Rule, from, end string) error {
	if from > end {
		return nil
	}
	dates, err := r.Dates(from, end)
	if err != nil {
		return err
	}
	if len(dates) == 0 {
		return nil
	}
	return store.AddDates(ctx, owner, r, dates)
}

func Generate(ctx context.Context, store Store, owner string, at time.Time) error {
	rows, err := store.Schedules(ctx, owner)
	if err != nil {
		return err
	}
	for _, row := range rows {
		if row.OwnerID != owner {
			return daily.ErrInvalid
		}
		today, err := domain.LocalDate(at, row.Rule.Timezone)
		if err != nil {
			return err
		}
		if row.GeneratedThrough >= horizon(today) || row.Rule.EndDate != "" && row.GeneratedThrough >= row.Rule.EndDate {
			continue
		}
		if err := store.LockRule(ctx, row.OwnerID, row.Rule.ID); err != nil {
			return err
		}
		current, err := store.Rule(ctx, row.OwnerID, row.Rule.ID)
		if errors.Is(err, daily.ErrNotFound) {
			continue
		}
		if err != nil {
			return err
		}
		if current.Revision != row.Rule.Revision {
			continue
		}
		if err := materialize(ctx, store, row.OwnerID, current, row.GeneratedThrough, today); err != nil {
			return err
		}
	}
	return store.EmitDue(ctx, owner, at)
}
