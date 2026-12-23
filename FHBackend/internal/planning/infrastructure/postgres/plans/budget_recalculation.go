package plandb

import (
	"context"
	"encoding/json"

	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/planning/infrastructure/postgres/plans/internal/dbgen"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

func (s *Store) BudgetPlanVariants(ctx context.Context, owner, month string, approved int64) ([]plans.BudgetPlanVariant, error) {
	rows, err := s.q.BudgetPlanVariants(ctx, dbgen.BudgetPlanVariantsParams{
		OwnerID: platformdb.EntityID(owner), BudgetMonth: month, ApprovedRevision: approved,
	})
	if err != nil {
		return nil, err
	}
	variants := make([]plans.BudgetPlanVariant, len(rows))
	for i, row := range rows {
		variants[i].SourceID, variants[i].ProposalID = row.ID.String(), row.ProposalID.String()
		if err := json.Unmarshal(row.Parameters, &variants[i].Parameters); err != nil {
			return nil, err
		}
	}
	return variants, nil
}
