package plans

import (
	"context"
	"errors"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/application/budgets"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

type BudgetPlanVariant struct {
	SourceID, ProposalID string
	Parameters           PlanInput
}

type BudgetRecalculator struct {
	Ports Ports
}

func (r BudgetRecalculator) LockOwner(ctx context.Context, owner string) error {
	return r.Ports.Store.LockOwner(ctx, owner)
}

func (r BudgetRecalculator) Recalculate(ctx context.Context, command daily.Session, month string) ([]budgets.PlanRecalculation, error) {
	if month < command.Today[:7] {
		return nil, nil
	}
	u, err := planningSession(ctx, command, r.Ports)
	if err != nil {
		return nil, err
	}
	variants, err := u.ports.Store.BudgetPlanVariants(ctx, u.Owner, month, u.approved)
	if err != nil {
		return nil, err
	}
	var results []budgets.PlanRecalculation
	for _, src := range variants {
		result, err := u.recalculateVariant(ctx, src)
		if err != nil {
			return nil, err
		}
		results = append(results, result)
	}
	return results, nil
}

func (u session) recalculateVariant(ctx context.Context, src BudgetPlanVariant) (budgets.PlanRecalculation, error) {
	result := budgets.PlanRecalculation{SourceID: src.SourceID}
	u.CommandID = src.ProposalID
	in := src.Parameters
	in.ParentID = ""
	v, err := u.build(ctx, in, Proposed)
	if err != nil {
		result.Status = "FAILED"
		switch {
		case errors.Is(err, daily.ErrNotFound), errors.Is(err, daily.ErrConflict):
			result.Reason = "SOURCE_CHANGED"
		case errors.Is(err, daily.ErrInvalid), errors.Is(err, plancalc.ErrInvalid):
			result.Reason = "INVALID_ASSUMPTIONS"
		case errors.Is(err, money.ErrRange):
			result.Reason = "AMOUNT_OUT_OF_RANGE"
		default:
			return budgets.PlanRecalculation{}, err
		}
		return result, nil
	}
	v.Parameters.ParentID = src.SourceID
	if err := u.persist(ctx, v); err != nil {
		return budgets.PlanRecalculation{}, err
	}
	result.Status, result.ProposalID = Proposed, v.ID
	return result, nil
}
