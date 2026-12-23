package notifications

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"

	"FinanceHelperBackend/internal/notifications/internal/dbgen"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
	"FinanceHelperBackend/internal/platform/postgres"
)

func sourceOwners(ctx context.Context, q *dbgen.Queries, after string) ([]string, error) {
	ids, err := q.NotificationOwners(ctx, dbgen.NotificationOwnersParams{AfterID: postgres.EntityID(after)})
	if err != nil {
		return nil, fmt.Errorf("list reminder owners: %w", err)
	}
	owners := make([]string, len(ids))
	for i, id := range ids {
		owners[i] = id.String()
	}
	return owners, nil
}

func sourceSignals(ctx context.Context, q *dbgen.Queries, owner string, at time.Time, leadDays int32) ([]signal, error) {
	rows, err := q.NotificationDeadlines(ctx, dbgen.NotificationDeadlinesParams{
		OwnerID: postgres.EntityID(owner), AtTime: timestamp(at), LeadDays: leadDays,
	})
	if err != nil {
		return nil, fmt.Errorf("read notification deadlines: %w", err)
	}
	signals := make([]signal, 0, len(rows)+1)
	for _, row := range rows {
		signals = append(signals, deadlineSignal(row))
	}

	plan, err := q.NotificationPlan(ctx, dbgen.NotificationPlanParams{OwnerID: postgres.EntityID(owner), AtTime: timestamp(at)})
	if errors.Is(err, pgx.ErrNoRows) {
		return signals, nil
	}
	if err != nil {
		return nil, fmt.Errorf("read notification plan: %w", err)
	}
	var months []plancalc.MonthPlan
	if err := json.Unmarshal(plan.Months, &months); err != nil {
		return nil, fmt.Errorf("decode notification plan months: %w", err)
	}
	if risk, ok := planRisk(plan.ID.String(), plan.CurrentMonth, months); ok {
		signals = append(signals, risk)
	}
	return signals, nil
}

func deadlineSignal(row dbgen.NotificationDeadlinesRow) signal {
	s := signal{Target: "/calendar/occurrences/" + row.ID.String(), EntityType: "OCCURRENCE", EntityID: row.ID.String(), Detail: row.DueDate.Time.Format(time.DateOnly)}
	date := row.DueDate.Time.Format("02.01.2006")
	prefix, subject, action := "PAYMENT", "Срок платежа", "Проверьте неоплаченную часть в календаре."
	s.Category = "PAYMENTS"
	switch row.Kind {
	case "DEBT":
		subject += " по долгу «" + row.Name + "»"
	case "RECURRING":
		subject += " «" + row.Name + "»"
	case "TARGET":
		s.Target = "/goals/" + s.EntityID
		s.Category, s.EntityType = "GOALS", "GOAL"
		prefix, subject, action = "GOAL", "Срок достижения цели", "Проверьте, сколько осталось накопить."
	case "GOAL", "SAVINGS":
		s.Category = "GOALS"
		prefix, subject, action = "SAVING", "Срок взноса в накопления", "Проверьте запланированный взнос в календаре."
	}
	switch {
	case row.DaysLeft < 0:
		s.Kind, s.Text = prefix+"_OVERDUE", subject+" истёк "+date+". "+action
	case row.DaysLeft == 0:
		s.Kind, s.Text = prefix+"_DUE", subject+" сегодня, "+date+". "+action
	default:
		s.Kind, s.Text = prefix+"_UPCOMING", subject+" — "+date+". "+action
	}
	return s
}

func planRisk(id, currentMonth string, months []plancalc.MonthPlan) (signal, bool) {
	risk := signal{Target: "/plans/" + id, Category: "DEFICIT", EntityType: "PLAN", EntityID: id}
	for _, m := range months {
		if m.Month < currentMonth {
			continue
		}
		if m.Deficit.IsPositive() {
			risk.Kind, risk.Detail = "DEFICIT", m.Month
			risk.Text = "В утверждённом плане на " + m.Month + " возможен дефицит к концу месяца. Проверьте актуальность плана."
			return risk, true
		}
		if m.TimingGap.IsPositive() && risk.Kind == "" {
			risk.Kind, risk.Detail = "TIMING_GAP", m.Month
			risk.Text = "По утверждённому плану на " + m.Month + " денег может не хватить к дате платежа. Проверьте актуальность плана."
		}
	}
	return risk, risk.Kind != ""
}
