package daily

import (
	"context"
	"strings"

	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func validRefund(id string, in RefundInput) bool {
	return ledger.ValidID(id) && (in.Allocations == nil || len(in.Allocations) > 0)
}

func (s *Service) Refund(ctx context.Context, p identity.Principal, meta Metadata, id string, in RefundInput) (Operation, error) {
	if !ledger.ValidID(id) {
		return Operation{}, validation.Field(ErrInvalid, "id", validation.InvalidID)
	}
	if !validRefund(id, in) {
		return Operation{}, validation.Field(ErrInvalid, "allocations", validation.Required)
	}
	payload := struct {
		PurchaseID string
		Refund     RefundInput
	}{id, in}
	return mutate(ctx, s, p, meta, "operation.refund", payload, func(ctx context.Context, u Session) (Operation, error) {
		return u.refund(ctx, id, in, "MANUAL")
	})
}

func (u Session) refund(ctx context.Context, id string, in RefundInput, source string) (Operation, error) {
	op := Operation{ID: newID(), Kind: Refund, PurchaseID: id, AccountID: in.AccountID, Amount: in.Amount,
		BusinessDate: in.BusinessDate, Description: strings.TrimSpace(in.Description), Source: source, Revision: 1}
	if err := u.validateOperation(op); err != nil {
		return Operation{}, err
	}
	purchase, err := u.lockPurchase(ctx, id, in.BusinessDate)
	if err != nil {
		return Operation{}, err
	}
	used, err := u.Operations.Refunded(ctx, u.Owner, id)
	if err != nil {
		return Operation{}, err
	}
	op.Allocations, err = RefundAllocations(purchase.Allocations, used, in)
	if err != nil {
		return Operation{}, err
	}
	return u.apply(ctx, nil, op, "REFUNDED")
}

func (u Session) lockPurchase(ctx context.Context, id, businessDate string) (Operation, error) {
	purchase, err := u.Operations.GetOperation(ctx, u.Owner, id, true)
	if err != nil {
		return Operation{}, err
	}
	if purchase.Deleted {
		return Operation{}, ErrConflict
	}
	if purchase.Kind != Expense {
		return Operation{}, validation.Field(ErrInvalid, "id", validation.Invalid)
	}
	if businessDate < purchase.BusinessDate {
		return Operation{}, validation.Field(ErrInvalid, "business_date", validation.OutOfRange)
	}
	return purchase, nil
}

func RefundAllocations(parts []Allocation, used map[string]money.Money, in RefundInput) ([]Allocation, error) {
	selected := in.Allocations
	if selected == nil && len(parts) == 1 {
		selected = []RefundPart{{AllocationID: parts[0].ID, Amount: in.Amount}}
	}
	if len(selected) == 0 || len(selected) > len(parts) {
		return nil, validation.Field(ErrInvalid, "allocations", validation.Invalid)
	}
	original := make(map[string]Allocation, len(parts))
	for _, part := range parts {
		original[part.ID] = part
	}
	result := make([]Allocation, 0, len(selected))
	left := in.Amount
	for i, choice := range selected {
		part, ok := original[choice.AllocationID]
		path := validation.Index("allocations", i)
		switch {
		case !ok:
			return nil, validation.Field(ErrInvalid, path+".allocation_id", validation.Invalid)
		case !choice.Amount.IsPositive():
			return nil, validation.Field(ErrInvalid, path+".amount", validation.Positive)
		case choice.Amount.Compare(left) > 0:
			return nil, validation.Field(ErrInvalid, path+".amount", validation.Mismatch)
		}
		delete(original, choice.AllocationID)
		remaining, err := part.Amount.Sub(used[choice.AllocationID])
		if err != nil || choice.Amount.Compare(remaining) > 0 {
			return nil, ErrRefundLimit
		}
		left, _ = left.Sub(choice.Amount)
		part.OriginalAllocationID = part.ID
		part.ID = newID()
		part.Amount = choice.Amount
		result = append(result, part)
	}
	if !left.IsZero() {
		return nil, validation.Field(ErrInvalid, "allocations", validation.Mismatch)
	}
	return result, nil
}
