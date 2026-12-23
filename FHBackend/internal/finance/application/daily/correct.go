package daily

import (
	"context"
	"slices"
	"strings"

	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func validateRevision(id string, revision int64) error {
	if !ledger.ValidID(id) {
		return validation.Field(ErrInvalid, "id", validation.InvalidID)
	}
	if revision < 1 {
		return validation.Field(ErrInvalid, "expected_revision", validation.Positive)
	}
	return nil
}

func (s *Service) UpdateOperation(ctx context.Context, p identity.Principal, meta Metadata, id string, in OperationPatch) (Operation, error) {
	if err := validateRevision(id, in.ExpectedRevision); err != nil {
		return Operation{}, err
	}
	if in == (OperationPatch{ExpectedRevision: in.ExpectedRevision}) {
		return Operation{}, validation.Field(ErrInvalid, "body", validation.Required)
	}
	payload := struct {
		ID    string
		Patch OperationPatch
	}{id, in}
	return mutate(ctx, s, p, meta, "operation.update", payload, func(ctx context.Context, u Session) (Operation, error) {
		old, err := u.lockRevision(ctx, id, in.ExpectedRevision)
		if err != nil {
			return Operation{}, err
		}
		if old.Kind == Adjustment {
			return Operation{}, ErrConflict
		}
		op := old
		op.Revision++
		if in.AccountID != nil {
			op.AccountID = *in.AccountID
		}
		if in.BusinessDate != nil {
			op.BusinessDate = *in.BusinessDate
		}
		if in.Amount != nil {
			op.Amount = *in.Amount
		}
		if in.Description != nil {
			op.Description = strings.TrimSpace(*in.Description)
		}
		if in.Merchant != nil {
			op.Merchant = strings.TrimSpace(*in.Merchant)
		}
		if in.MCC != nil {
			op.MCC = *in.MCC
		}
		if in.TargetAccountID != nil {
			if op.Kind != Transfer {
				return Operation{}, validation.Field(ErrInvalid, "target_account_id", validation.Unexpected)
			}
			op.TargetAccountID = *in.TargetAccountID
		}
		if err := u.validateOperation(op); err != nil {
			return Operation{}, err
		}
		classified := in.Category != nil || in.Allocations != nil
		if op.Kind == Refund || op.Kind == Transfer {
			if err := unexpectedClassification(in.Category != nil, in.Allocations != nil, in.Merchant != nil, in.MCC != nil); err != nil {
				return Operation{}, err
			}
		}
		if op.Kind == Refund {
			if op.Amount != old.Amount {
				return Operation{}, validation.Field(ErrInvalid, "amount", validation.Unexpected)
			}
			if _, err := u.lockPurchase(ctx, old.PurchaseID, op.BusinessDate); err != nil {
				return Operation{}, err
			}
		}
		if op.Kind == Expense && (moneyChanged(&old, op) || classified) {
			if err := u.requireNoRefunds(ctx, op.ID); err != nil {
				return Operation{}, err
			}
		}
		if classified {
			var parts []AllocationInput
			if in.Allocations != nil {
				parts = *in.Allocations
			}
			op.Allocations, err = u.classify(ctx, op, in.Category, parts)
			if err != nil {
				return Operation{}, err
			}
		} else if op.Amount != old.Amount && (op.Kind == Income || op.Kind == Expense) {
			if len(old.Allocations) != 1 {
				return Operation{}, validation.Field(ErrInvalid, "allocations", validation.Required)
			}
			op.Allocations = slices.Clone(old.Allocations)
			op.Allocations[0].Amount = op.Amount
		}
		return u.apply(ctx, &old, op, "UPDATED")
	})
}

func (s *Service) DeleteOperation(ctx context.Context, p identity.Principal, meta Metadata, id string, expectedRevision int64) (Operation, error) {
	if err := validateRevision(id, expectedRevision); err != nil {
		return Operation{}, err
	}
	payload := struct {
		ID       string
		Revision int64
	}{id, expectedRevision}
	return mutate(ctx, s, p, meta, "operation.delete", payload, func(ctx context.Context, u Session) (Operation, error) {
		old, err := u.lockRevision(ctx, id, expectedRevision)
		if err != nil {
			return Operation{}, err
		}
		switch old.Kind {
		case Expense:
			if err := u.requireNoRefunds(ctx, id); err != nil {
				return Operation{}, err
			}
		case Refund:
			if _, err := u.lockPurchase(ctx, old.PurchaseID, old.BusinessDate); err != nil {
				return Operation{}, err
			}
		}
		op := old
		op.Deleted = true
		op.Revision++
		return u.apply(ctx, &old, op, "DELETED")
	})
}

func (u Session) lockRevision(ctx context.Context, id string, expected int64) (Operation, error) {
	op, err := u.Operations.GetOperation(ctx, u.Owner, id, true)
	if err != nil {
		return Operation{}, err
	}
	if op.Deleted || op.Revision != expected {
		return Operation{}, ErrConflict
	}
	return op, nil
}

func (u Session) requireNoRefunds(ctx context.Context, id string) error {
	refunded, err := u.Operations.Refunded(ctx, u.Owner, id)
	if err != nil {
		return err
	}
	if len(refunded) > 0 {
		return ErrHasRefunds
	}
	return nil
}
