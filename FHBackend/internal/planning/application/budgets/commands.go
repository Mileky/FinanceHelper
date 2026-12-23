package budgets

import (
	"context"
	"errors"
	"math"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

const confirmScope = "budget.confirm"

func resolveLimits(ctx context.Context, u daily.Session, in []LimitInput) ([]Limit, error) {
	limits := make([]Limit, 0, len(in))
	seen := make(map[daily.CategoryRef]bool, len(in))
	for i, item := range in {
		if seen[item.Category] {
			return nil, validation.Field(daily.ErrInvalid, validation.Index("limits", i)+".category", validation.Duplicate)
		}
		if item.Amount.Kopecks() < 0 {
			return nil, validation.Field(daily.ErrInvalid, validation.Index("limits", i)+".amount", validation.NonNegative)
		}
		seen[item.Category] = true
		category, err := u.Snapshot(ctx, daily.Expense, item.Category)
		if errors.Is(err, daily.ErrInvalid) {
			return nil, validation.Field(err, validation.Index("limits", i)+".category", validation.Invalid)
		}
		if err != nil {
			return nil, err
		}
		limits = append(limits, Limit{Category: category, Amount: item.Amount})
	}
	return limits, nil
}

func (s *Service) Save(ctx context.Context, p identity.Principal, meta daily.Metadata, month string, in SaveInput) (Version, error) {
	switch {
	case in.ExpectedRevision < 0:
		return Version{}, validation.Field(daily.ErrInvalid, "expected_revision", validation.NonNegative)
	case in.TotalLimit.Kopecks() < 0:
		return Version{}, validation.Field(daily.ErrInvalid, "total_limit", validation.NonNegative)
	case in.Limits == nil:
		return Version{}, validation.Field(daily.ErrInvalid, "limits", validation.Required)
	}
	return s.change(ctx, p, meta, month, "budget.save", in, in.ExpectedRevision, func(ctx context.Context, u daily.Session, _ *Version) (Version, error) {
		limits, err := resolveLimits(ctx, u, in.Limits)
		if err != nil {
			return Version{}, err
		}
		return Version{Status: Draft, TotalLimit: in.TotalLimit, Limits: limits}, nil
	})
}

func (s *Service) Confirm(ctx context.Context, p identity.Principal, meta daily.Metadata, month string, in ConfirmInput) (Version, error) {
	if in.ExpectedRevision < 1 {
		return Version{}, validation.Field(daily.ErrInvalid, "expected_revision", validation.Positive)
	}
	return s.change(ctx, p, meta, month, confirmScope, in, in.ExpectedRevision, approve)
}

func approve(ctx context.Context, u daily.Session, latest *Version) (Version, error) {
	if latest == nil || latest.Status != Draft {
		return Version{}, daily.ErrConflict
	}
	for _, l := range latest.Limits {
		if l.Category.UserCategoryID == "" {
			continue
		}
		ref := daily.CategoryRef{UserCategoryID: l.Category.UserCategoryID}
		category, err := u.Snapshot(ctx, daily.Expense, ref)
		if err != nil {
			return Version{}, err
		}
		if category.SystemCode != l.Category.SystemCode {
			return Version{}, daily.ErrConflict
		}
	}
	v := *latest
	v.Status = Approved
	return v, nil
}

type edit func(context.Context, daily.Session, *Version) (Version, error)

func (s *Service) change(ctx context.Context, p identity.Principal, meta daily.Metadata, month, scope string, input any, expected int64, next edit) (Version, error) {
	return withinBudget(ctx, s, p, month, scope == confirmScope, func(ctx context.Context, u session) (Version, error) {
		payload := struct {
			Month string
			Input any
		}{month, input}
		return daily.Execute(ctx, u.Session, meta, scope, payload, func(ctx context.Context, command daily.Session) (Version, error) {
			state, err := current(ctx, u.store, u.Owner, month)
			if err != nil {
				return Version{}, err
			}
			var revision int64
			if state.Latest != nil {
				revision = state.Latest.Revision
			}
			if revision != expected || revision == math.MaxInt64 {
				return Version{}, daily.ErrConflict
			}
			v, err := next(ctx, command, state.Latest)
			if err != nil {
				return Version{}, err
			}
			v.Month, v.Revision, v.CreatedAt = month, revision+1, u.At
			v.Warnings = planWarnings(v)
			if err := u.store.Append(ctx, u.Owner, v); err != nil {
				return Version{}, err
			}
			if v.Status == Approved {
				ref := MonthRef{u.Owner, month}
				levels, err := calculateLevels(ctx, u.store, ref, v, u.At)
				if err != nil {
					return Version{}, err
				}
				if err := u.store.SyncThresholds(ctx, ref, v.Revision, levels, u.At); err != nil {
					return Version{}, err
				}
				v.Recalculations, err = u.plans.Recalculate(ctx, command, month)
				if err != nil {
					return Version{}, err
				}
			}
			return v, nil
		})
	})
}
