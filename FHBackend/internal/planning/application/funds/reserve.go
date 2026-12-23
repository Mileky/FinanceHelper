package funds

import (
	"context"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func (u session) reserve(ctx context.Context) (Reserve, error) {
	state, err := u.store.Read(ctx, u.Owner, u.Today)
	return state.Reserve, err
}

func (s *Service) Reserve(ctx context.Context, p identity.Principal) (Reserve, error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (Reserve, error) { return u.reserve(ctx) })
}

func (s *Service) Configure(ctx context.Context, p identity.Principal, m daily.Metadata, in ReserveInput) (Reserve, error) {
	switch {
	case in.ExpectedRevision < 0:
		return Reserve{}, validation.Field(daily.ErrInvalid, "expected_revision", validation.NonNegative)
	case in.Enabled == nil && in.MonthsTarget == nil && in.CustomTargetAmount == nil && in.EssentialMonthly == nil && in.Priority == nil:
		return Reserve{}, validation.Field(daily.ErrInvalid, "body", validation.Required)
	case in.MonthsTarget != nil && (*in.MonthsTarget < 3 || *in.MonthsTarget > 6):
		return Reserve{}, validation.Field(daily.ErrInvalid, "months_target", validation.OutOfRange)
	case in.Priority != nil && (*in.Priority < 1 || *in.Priority > 100):
		return Reserve{}, validation.Field(daily.ErrInvalid, "priority", validation.OutOfRange)
	case in.EssentialMonthly != nil && in.EssentialMonthly.Kopecks() < 0:
		return Reserve{}, validation.Field(daily.ErrInvalid, "essential_monthly", validation.NonNegative)
	case in.CustomTargetAmount != nil && in.CustomTargetAmount.Kopecks() < 0:
		return Reserve{}, validation.Field(daily.ErrInvalid, "custom_target_amount", validation.NonNegative)
	case in.ReleaseAllocations && (in.Enabled == nil || *in.Enabled):
		return Reserve{}, validation.Field(daily.ErrInvalid, "release_allocations", validation.Mismatch)
	}
	return mutate(ctx, s, p, m, "configure", "", in, nil, func(ctx context.Context, u session) (Reserve, error) {
		r, err := u.reserve(ctx)
		if err != nil {
			return Reserve{}, err
		}
		if r.Revision != in.ExpectedRevision {
			return Reserve{}, daily.ErrConflict
		}
		if in.Enabled != nil {
			r.Enabled = *in.Enabled
		}
		if in.MonthsTarget != nil {
			r.MonthsTarget = *in.MonthsTarget
		}
		if in.Priority != nil {
			r.Priority = *in.Priority
		}
		if in.EssentialMonthly != nil {
			r.EssentialMonthly = *in.EssentialMonthly
			r.Basis = Manual
			if in.EssentialMonthly.IsZero() {
				r.Basis = Historical
			}
		}
		if in.CustomTargetAmount != nil {
			r.CustomTargetAmount = in.CustomTargetAmount
			if in.CustomTargetAmount.IsZero() {
				r.CustomTargetAmount = nil
			}
		}
		if !r.Enabled && r.Allocated.IsPositive() {
			if !in.ReleaseAllocations {
				return Reserve{}, daily.ErrConflict
			}
			if err := u.store.Release(ctx, u.Owner, ""); err != nil {
				return Reserve{}, err
			}
		}
		if err := u.store.SaveReserve(ctx, u.Owner, r); err != nil {
			return Reserve{}, err
		}
		return u.reserve(ctx)
	})
}

func (s *Service) AllocateReserve(ctx context.Context, p identity.Principal, m daily.Metadata, in AllocationInput) (Reserve, error) {
	if err := in.validate(); err != nil {
		return Reserve{}, err
	}
	return mutate(ctx, s, p, m, "reserve.allocate", "", in, []string{in.AccountID}, func(ctx context.Context, u session) (Reserve, error) {
		r, err := u.reserve(ctx)
		if err != nil {
			return Reserve{}, err
		}
		if !r.Enabled || r.Revision != in.ExpectedRevision {
			return Reserve{}, daily.ErrConflict
		}
		if in.unchanged(r.Allocations) {
			return r, nil
		}
		if err := u.store.Allocate(ctx, u.Owner, "", in.AccountID, *in.Amount); err != nil {
			return Reserve{}, err
		}
		if err := u.store.SaveReserve(ctx, u.Owner, r); err != nil {
			return Reserve{}, err
		}
		return u.reserve(ctx)
	})
}
