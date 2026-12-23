package application

import (
	"context"
	"errors"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func (u session) lock(ctx context.Context, id string, revision int64) (Occurrence, error) {
	if !ledger.ValidID(id) {
		return Occurrence{}, validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	}
	if revision < 1 {
		return Occurrence{}, validation.Field(daily.ErrInvalid, "expected_revision", validation.Positive)
	}
	o, err := u.store.Read(ctx, u.Owner, id, u.At, true)
	if err != nil {
		return Occurrence{}, err
	}
	if o.Revision != revision || o.Kind != "RECURRING" || o.Status == "SKIPPED" || o.Status == "CANCELLED" {
		return Occurrence{}, daily.ErrConflict
	}
	return o, nil
}

func (u session) reload(ctx context.Context, id string) (Occurrence, error) {
	return u.store.Read(ctx, u.Owner, id, u.At, false)
}

func (u session) preparePayment(ctx context.Context, o Occurrence, amount money.Money, adjusted *money.Money) error {
	if !amount.IsPositive() {
		return validation.Field(daily.ErrInvalid, "amount", validation.Positive)
	}
	if o.Status == "PAID" {
		return daily.ErrConflict
	}
	plan := o.PlannedAmount
	if adjusted != nil {
		if o.AmountMode != "ESTIMATED" {
			return validation.Field(daily.ErrInvalid, "adjusted_amount", validation.Unexpected)
		}
		if !adjusted.IsPositive() {
			return validation.Field(daily.ErrInvalid, "adjusted_amount", validation.Positive)
		}
		plan = *adjusted
	}
	left, err := plan.Sub(o.PaidAmount)
	if err != nil || amount.Compare(left) > 0 {
		return daily.ErrConflict
	}
	if plan != o.PlannedAmount {
		return u.store.Adjust(ctx, u.Owner, o.ID, plan)
	}
	return nil
}

func (s *Service) Match(ctx context.Context, p identity.Principal, meta daily.Metadata, id string, in MatchInput) (Occurrence, error) {
	if !ledger.ValidID(in.OperationID) {
		return Occurrence{}, validation.Field(daily.ErrInvalid, "operation_id", validation.InvalidID)
	}
	return mutate(ctx, s, p, meta, "match", id, in, func(ctx context.Context, u session) (Occurrence, error) {
		return u.match(ctx, id, in)
	})
}

func ImportMatch(ctx context.Context, u daily.Session, store Store, m daily.Metadata, id string, in MatchInput) (Occurrence, error) {
	if !ledger.ValidID(in.OperationID) {
		return Occurrence{}, validation.Field(daily.ErrInvalid, "operation_id", validation.InvalidID)
	}
	payload := struct {
		ID    string
		Input MatchInput
	}{id, in}
	return daily.ExecuteImport(ctx, u, m, "match", payload, func(ctx context.Context, command daily.Session) (Occurrence, error) {
		s := session{command, store}
		return s.match(ctx, id, in)
	})
}

func (u session) match(ctx context.Context, id string, in MatchInput) (Occurrence, error) {
	op, err := u.Operations.GetOperation(ctx, u.Owner, in.OperationID, true)
	if err != nil {
		return Occurrence{}, err
	}
	o, err := u.lock(ctx, id, in.ExpectedRevision)
	if err != nil {
		return Occurrence{}, err
	}
	if op.Deleted || op.Kind != o.Direction {
		return Occurrence{}, daily.ErrConflict
	}
	if err = u.preparePayment(ctx, o, op.Amount, in.AdjustedAmount); err != nil {
		return Occurrence{}, err
	}
	if err = u.store.Attach(ctx, u.Owner, id, op.ID, u.Meta.RequestID); err != nil {
		return Occurrence{}, err
	}
	return u.reload(ctx, id)
}

func (s *Service) Unmatch(ctx context.Context, p identity.Principal, meta daily.Metadata, id, operationID string, expected int64) (Occurrence, error) {
	if !ledger.ValidID(operationID) {
		return Occurrence{}, validation.Field(daily.ErrInvalid, "operation_id", validation.InvalidID)
	}
	input := MatchInput{ExpectedRevision: expected, OperationID: operationID}
	return mutate(ctx, s, p, meta, "unmatch", id, input, func(ctx context.Context, u session) (Occurrence, error) {
		if _, err := u.Operations.GetOperation(ctx, u.Owner, operationID, true); err != nil {
			return Occurrence{}, err
		}
		if _, err := u.lock(ctx, id, expected); err != nil {
			return Occurrence{}, err
		}
		return u.store.Detach(ctx, u.Owner, id, operationID, u.At)
	})
}

func (s *Service) Confirm(ctx context.Context, p identity.Principal, meta daily.Metadata, id string, in ConfirmInput) (Occurrence, error) {
	return mutate(ctx, s, p, meta, "confirm", id, in, func(ctx context.Context, u session) (Occurrence, error) {
		if _, err := u.Accounts.LockAccounts(ctx, u.Owner, []string{in.AccountID}); err != nil {
			if errors.Is(err, daily.ErrInvalid) {
				return Occurrence{}, validation.Field(err, "account_id", validation.InvalidID)
			}
			return Occurrence{}, err
		}
		o, err := u.lock(ctx, id, in.ExpectedRevision)
		if err != nil {
			return Occurrence{}, err
		}
		if err := u.preparePayment(ctx, o, in.Amount, in.AdjustedAmount); err != nil {
			return Occurrence{}, err
		}
		category := in.Category
		if category == nil {
			category = o.Category
		}
		if category == nil {
			return Occurrence{}, validation.Field(daily.ErrInvalid, "category", validation.Required)
		}
		op, err := u.PostOperation(ctx, daily.OperationInput{Kind: o.Direction, AccountID: in.AccountID,
			Amount: in.Amount, BusinessDate: in.BusinessDate, Category: category, Description: o.Name})
		if err != nil {
			return Occurrence{}, err
		}
		if err := u.store.Attach(ctx, u.Owner, id, op.ID, u.Meta.RequestID); err != nil {
			return Occurrence{}, err
		}
		return u.reload(ctx, id)
	})
}

func (s *Service) Skip(ctx context.Context, p identity.Principal, meta daily.Metadata, id string, expected int64) (Occurrence, error) {
	return mutate(ctx, s, p, meta, "skip", id, expected, func(ctx context.Context, u session) (Occurrence, error) {
		o, err := u.lock(ctx, id, expected)
		if err != nil {
			return Occurrence{}, err
		}
		if !o.PaidAmount.IsZero() {
			return Occurrence{}, daily.ErrConflict
		}
		if err := u.store.Skip(ctx, u.Owner, id); err != nil {
			return Occurrence{}, err
		}
		return u.reload(ctx, id)
	})
}
