package plandb

import (
	"context"
	"encoding/json"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/planning/infrastructure/postgres/plans/internal/dbgen"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

type saving struct {
	GoalID  string      `json:"goal_id,omitempty"`
	Name    string      `json:"name"`
	DueDate string      `json:"due_date"`
	Amount  money.Money `json:"amount"`
}

func (s *Store) ProjectSavings(ctx context.Context, owner, zone string, v plans.Version) error {
	start, err := time.Parse("2006-01", v.Snapshot.Input.AsOf[:7])
	if err != nil {
		return err
	}
	if err := s.q.RetireSavings(ctx, dbgen.RetireSavingsParams{
		OwnerID: platformdb.EntityID(owner), MonthStart: pgtype.Date{Time: start, Valid: true},
	}); err != nil {
		return err
	}
	names := make(map[string]string)
	for _, g := range v.Snapshot.Input.Goals {
		names[g.ID] = g.Name
	}
	dates := make(map[string]string)
	for _, g := range v.Result.Goals {
		dates[g.GoalID] = g.TargetDate
	}
	items := []saving{}
	for i, m := range v.Result.Months {
		end := start.AddDate(0, i+1, -1).Format(time.DateOnly)
		if m.Reserve.IsPositive() {
			items = append(items, saving{Name: "Финансовая подушка", DueDate: end, Amount: m.Reserve})
		}
		for _, g := range m.Goals {
			if !g.Amount.IsPositive() {
				continue
			}
			due := end
			if date := dates[g.GoalID]; date >= v.Snapshot.Input.AsOf && date[:7] == m.Month {
				due = date
			}
			items = append(items, saving{GoalID: g.GoalID, Name: names[g.GoalID], DueDate: due, Amount: g.Amount})
		}
	}
	raw, err := json.Marshal(items)
	if err != nil {
		return err
	}
	return dbError(s.q.ProjectSavings(ctx, dbgen.ProjectSavingsParams{
		OwnerID: platformdb.EntityID(owner), PlanID: platformdb.EntityID(v.ID), Zone: zone, Items: raw,
	}))
}
