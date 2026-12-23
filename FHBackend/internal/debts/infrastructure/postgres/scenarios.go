package debtdb

import (
	"context"
	"encoding/json"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/debts/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
)

func (s *Store) SaveScenario(ctx context.Context, owner string, v debts.Scenario) error {
	user, err := requiredID(owner)
	if err != nil {
		return err
	}
	if !ledger.ValidID(v.ID) || v.ParentID != "" && !ledger.ValidID(v.ParentID) {
		return daily.ErrInvalid
	}
	snapshot, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return dbError(s.q.AppendScenario(ctx, dbgen.AppendScenarioParams{OwnerID: user, Snapshot: snapshot}))
}

func (s *Store) Scenario(ctx context.Context, owner, id string) (debts.Scenario, error) {
	user, item, err := key(owner, id)
	if err != nil {
		return debts.Scenario{}, err
	}
	record, err := s.q.Scenario(ctx, dbgen.ScenarioParams{OwnerID: user, ID: item})
	if err != nil {
		return debts.Scenario{}, dbError(err)
	}
	var v debts.Scenario
	if err := json.Unmarshal(record, &v); err != nil {
		return debts.Scenario{}, err
	}
	return v, nil
}
