package funds

import (
	"context"
	"strings"
	"unicode"
	"unicode/utf8"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func validateGoal(g Goal) error {
	switch {
	case strings.TrimSpace(g.Name) == "":
		return validation.Field(daily.ErrInvalid, "name", validation.Required)
	case !utf8.ValidString(g.Name) || utf8.RuneCountInString(g.Name) > 120 || strings.IndexFunc(g.Name, unicode.IsControl) >= 0:
		return validation.Field(daily.ErrInvalid, "name", validation.Invalid)
	case !g.TargetAmount.IsPositive():
		return validation.Field(daily.ErrInvalid, "target_amount", validation.Positive)
	case !ledger.ValidDate(g.TargetDate):
		return validation.Field(daily.ErrInvalid, "target_date", validation.InvalidDate)
	case g.Priority < 1 || g.Priority > 100:
		return validation.Field(daily.ErrInvalid, "priority", validation.OutOfRange)
	}
	return nil
}

func (s *Service) Create(ctx context.Context, p identity.Principal, m daily.Metadata, in CreateInput) (Goal, error) {
	g := Goal{Name: in.Name, TargetAmount: in.TargetAmount, TargetDate: in.TargetDate, Priority: in.Priority, Status: Active}
	if err := validateGoal(g); err != nil {
		return Goal{}, err
	}
	if len(in.Allocations) > 100 {
		return Goal{}, validation.Field(daily.ErrInvalid, "allocations", validation.OutOfRange)
	}
	keys := make([]string, 0, len(in.Allocations))
	seen := make(map[string]bool)
	for i, a := range in.Allocations {
		switch {
		case !ledger.ValidID(a.AccountID):
			return Goal{}, validation.Field(daily.ErrInvalid, validation.Index("allocations", i)+".account_id", validation.InvalidID)
		case !a.Amount.IsPositive():
			return Goal{}, validation.Field(daily.ErrInvalid, validation.Index("allocations", i)+".amount", validation.Positive)
		case seen[a.AccountID]:
			return Goal{}, validation.Field(daily.ErrInvalid, validation.Index("allocations", i)+".account_id", validation.Duplicate)
		}
		keys = append(keys, a.AccountID)
		seen[a.AccountID] = true
	}
	return mutate(ctx, s, p, m, "create", "", in, keys, func(ctx context.Context, u session) (Goal, error) {
		g.ID = u.CommandID
		g.Name = strings.TrimSpace(g.Name)
		if err := u.store.InsertGoal(ctx, u.Owner, g); err != nil {
			return Goal{}, err
		}
		for _, a := range in.Allocations {
			if err := u.store.Allocate(ctx, u.Owner, g.ID, a.AccountID, a.Amount); err != nil {
				return Goal{}, err
			}
		}
		return u.goal(ctx, g.ID)
	})
}

func (s *Service) Update(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in UpdateInput) (Goal, error) {
	switch {
	case !ledger.ValidID(id):
		return Goal{}, validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	case in.ExpectedRevision < 1:
		return Goal{}, validation.Field(daily.ErrInvalid, "expected_revision", validation.Positive)
	case in.Name == nil && in.TargetAmount == nil && in.TargetDate == nil && in.Priority == nil && in.Status == nil:
		return Goal{}, validation.Field(daily.ErrInvalid, "body", validation.Required)
	}
	return mutate(ctx, s, p, m, "update", id, in, nil, func(ctx context.Context, u session) (Goal, error) {
		g, err := u.goal(ctx, id)
		if err != nil {
			return Goal{}, err
		}
		if g.Status == Archived || g.Revision != in.ExpectedRevision {
			return Goal{}, daily.ErrConflict
		}
		if in.Name != nil {
			g.Name = *in.Name
		}
		if in.TargetAmount != nil {
			g.TargetAmount = *in.TargetAmount
		}
		if in.TargetDate != nil {
			g.TargetDate = *in.TargetDate
		}
		if in.Priority != nil {
			g.Priority = *in.Priority
		}
		if in.Status != nil {
			g.Status = *in.Status
		}
		if err := validateGoal(g); err != nil {
			return Goal{}, err
		}
		if in.ReleaseAllocations && g.Status != Archived {
			return Goal{}, validation.Field(daily.ErrInvalid, "release_allocations", validation.Mismatch)
		}
		g.Name = strings.TrimSpace(g.Name)
		switch g.Status {
		case Active:
		case Achieved:
			if g.Allocated.Compare(g.TargetAmount) < 0 {
				return Goal{}, daily.ErrConflict
			}
		case Archived:
			if g.Allocated.IsPositive() && !in.ReleaseAllocations {
				return Goal{}, daily.ErrConflict
			}
			if err := u.store.Release(ctx, u.Owner, id); err != nil {
				return Goal{}, err
			}
		default:
			return Goal{}, validation.Field(daily.ErrInvalid, "status", validation.Invalid)
		}
		if err := u.store.UpdateGoal(ctx, u.Owner, g); err != nil {
			return Goal{}, err
		}
		return u.goal(ctx, id)
	})
}

func (in AllocationInput) validate() error {
	switch {
	case !ledger.ValidID(in.AccountID):
		return validation.Field(daily.ErrInvalid, "account_id", validation.InvalidID)
	case in.ExpectedRevision < 1:
		return validation.Field(daily.ErrInvalid, "expected_revision", validation.Positive)
	case in.Amount == nil:
		return validation.Field(daily.ErrInvalid, "amount", validation.Required)
	case in.Amount.Kopecks() < 0:
		return validation.Field(daily.ErrInvalid, "amount", validation.NonNegative)
	}
	return nil
}

func (in AllocationInput) unchanged(rows []Allocation) bool {
	for _, row := range rows {
		if row.AccountID == in.AccountID {
			return row.Amount == *in.Amount
		}
	}
	return in.Amount.IsZero()
}

func (s *Service) Allocate(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in AllocationInput) (Goal, error) {
	if !ledger.ValidID(id) {
		return Goal{}, validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	}
	if err := in.validate(); err != nil {
		return Goal{}, err
	}
	return mutate(ctx, s, p, m, "allocate", id, in, []string{in.AccountID}, func(ctx context.Context, u session) (Goal, error) {
		g, err := u.goal(ctx, id)
		if err != nil {
			return Goal{}, err
		}
		if g.Status != Active || g.Revision != in.ExpectedRevision {
			return Goal{}, daily.ErrConflict
		}
		if in.unchanged(g.Allocations) {
			return g, nil
		}
		if err := u.store.Allocate(ctx, u.Owner, id, in.AccountID, *in.Amount); err != nil {
			return Goal{}, err
		}
		if err := u.store.UpdateGoal(ctx, u.Owner, g); err != nil {
			return Goal{}, err
		}
		return u.goal(ctx, id)
	})
}
