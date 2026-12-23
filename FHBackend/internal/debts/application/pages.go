package debts

import (
	"cmp"
	"context"
	"slices"
	"strconv"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func page[T any](items []T, f daily.Filter, key func(T) string) (daily.Page[T], error) {
	var empty daily.Page[T]
	n, err := f.PageSize()
	if err != nil {
		return empty, err
	}
	if f.Cursor != "" {
		pos := slices.IndexFunc(items, func(i T) bool { return key(i) == f.Cursor })
		if pos < 0 {
			return empty, invalid("cursor", validation.Invalid)
		}
		items = items[pos+1:]
	}
	out := daily.Page[T]{Items: items}
	if out.Items == nil {
		out.Items = []T{}
	}
	if len(items) > n {
		out.Items = items[:n]
		out.Pagination = daily.Pagination{HasMore: true, NextCursor: key(items[n-1])}
	}
	return out, nil
}

func (s *Service) List(ctx context.Context, p identity.Principal, f daily.Filter) (daily.Page[View], error) {
	return inTransaction(ctx, s.work.WithinSnapshot, p, func(ctx context.Context, u session) (daily.Page[View], error) {
		rows, err := u.store.DebtPage(ctx, u.Owner, f)
		if err != nil {
			return daily.Page[View]{}, err
		}
		result := daily.Page[View]{Items: make([]View, 0, len(rows.Items)), Pagination: rows.Pagination}
		for _, d := range rows.Items {
			v, err := describe(d, u.At)
			if err != nil {
				return daily.Page[View]{}, err
			}
			result.Items = append(result.Items, v)
		}
		return result, nil
	})
}

func (s *Service) Schedule(ctx context.Context, p identity.Principal, id string, f daily.Filter) (daily.Page[Version], error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (daily.Page[Version], error) {
		d, err := u.read(ctx, id, false)
		if err != nil {
			return daily.Page[Version]{}, err
		}
		day, err := localDate(d.Timezone, u.At)
		if err != nil {
			return daily.Page[Version]{}, err
		}
		rows := slices.Clone(d.Versions)
		slices.Reverse(rows)
		result, err := page(rows, f, func(v Version) string { return strconv.FormatInt(v.Revision, 10) })
		if err != nil {
			return daily.Page[Version]{}, err
		}
		for i, v := range result.Items {
			result.Items[i], err = d.progress(v, day)
			if err != nil {
				return daily.Page[Version]{}, err
			}
		}
		return result, nil
	})
}

func (s *Service) Facts(ctx context.Context, p identity.Principal, id string, f daily.Filter) (daily.Page[Fact], error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (daily.Page[Fact], error) {
		d, err := u.read(ctx, id, false)
		if err != nil {
			return daily.Page[Fact]{}, err
		}
		if f.Kind == statement && d.Kind != "CARD" {
			return daily.Page[Fact]{}, daily.ErrConflict
		}
		rows := make([]Fact, 0, len(d.Facts))
		for _, v := range slices.Backward(d.Facts) {
			if f.Kind == "" || f.Kind == v.Kind {
				rows = append(rows, v)
			}
		}
		if len(d.ReversedPayments) > 0 && (f.Kind == "" || f.Kind == payment) {
			rows = append(rows, d.ReversedPayments...)
			slices.SortFunc(rows, func(a, b Fact) int { return cmp.Compare(b.Revision, a.Revision) })
		}
		return page(rows, f, func(v Fact) string { return strconv.FormatInt(v.Revision, 10) })
	})
}

func (s *Service) ListScenarios(ctx context.Context, p identity.Principal, f daily.Filter) (daily.Page[Scenario], error) {
	return inTransaction(ctx, s.work.WithinSnapshot, p, func(ctx context.Context, u session) (daily.Page[Scenario], error) {
		return u.store.ScenarioPage(ctx, u.Owner, f)
	})
}

func (s *Service) GetScenario(ctx context.Context, p identity.Principal, id string) (Scenario, error) {
	if !ledger.ValidID(id) {
		return Scenario{}, invalid("id", validation.InvalidID)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (Scenario, error) { return u.store.Scenario(ctx, u.Owner, id) })
}
