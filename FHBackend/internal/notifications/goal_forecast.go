package notifications

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/analytics/indicators"
	"FinanceHelperBackend/internal/notifications/internal/dbgen"
	"FinanceHelperBackend/internal/platform/postgres"
)

type goalCheck struct {
	Conditions indicators.GoalConditions
	Status     string
	Date       string
}

func syncGoalForecasts(ctx context.Context, tx pgx.Tx, q *dbgen.Queries, owner pgtype.UUID, at time.Time, cfg Settings) error {
	scope := dbgen.OpenSignalsParams{OwnerID: owner, EntityTypes: []string{"GOAL_FORECAST"}}
	day, err := q.GoalForecastDay(ctx, dbgen.GoalForecastDayParams{AtTime: timestamp(at), OwnerID: owner})
	if errors.Is(err, pgx.ErrNoRows) {
		return replace(ctx, q, scope, cfg, nil)
	}
	if err != nil {
		return err
	}
	forecasts, err := indicators.GoalForecasts(ctx, tx, owner.String(), day.Time.Format(time.DateOnly))
	if err != nil {
		return err
	}
	rows, err := q.GoalForecastStates(ctx, owner)
	if err != nil {
		return err
	}
	saved := make(map[string]dbgen.GoalForecastStatesRow, len(rows))
	for _, r := range rows {
		saved[r.GoalID.String()] = r
	}
	for _, g := range forecasts {
		last, ok := saved[g.ID]
		delete(saved, g.ID)
		if g.Forecast.Reason == "INCOMPLETE_PROJECTION" {
			continue
		}
		var prev goalCheck
		var reason string
		if ok {
			if err := json.Unmarshal(last.State, &prev); err != nil {
				return err
			}
			reason = g.Conditions.Change(prev.Conditions)
		} else if g.PlanProjection != nil && g.PlanComparison != nil && g.PlanComparison.Changed {
			prev = approvedGoal(g)
			reason = g.PlanComparison.Reason
		}
		next := goalCheck{Conditions: g.Conditions, Status: g.Forecast.Status, Date: g.Forecast.ProjectedDate}
		if ok && prev == next {
			continue
		}
		kind := goalTransition(prev, next)
		if kind == "GOAL_DEADLINE_MISSED" && reason == "" && g.TargetDate < g.Forecast.AsOf {
			kind = ""
		}
		rev := last.Revision + 1
		if kind != "" || ok && prev.Status != next.Status {
			scope.Resource = postgres.EntityID(g.ID)
			var signals []signal
			if kind != "" {
				signals = []signal{{Category: "GOALS", Kind: kind, EntityType: "GOAL_FORECAST", EntityID: g.ID, Target: "/goals/" + g.ID,
					Detail: strconv.FormatInt(rev, 10), Text: goalText(g, kind, reason)}}
			}
			if err := replace(ctx, q, scope, cfg, signals); err != nil {
				return err
			}
		}
		data, err := json.Marshal(next)
		if err != nil {
			return err
		}
		if err := q.SaveGoalForecastState(ctx, dbgen.SaveGoalForecastStateParams{
			OwnerID: owner, GoalID: postgres.EntityID(g.ID), Revision: rev, State: data,
		}); err != nil {
			return err
		}
	}
	for _, old := range saved {
		scope.Resource = old.GoalID
		if err := replace(ctx, q, scope, cfg, nil); err != nil {
			return err
		}
	}
	return nil
}

func approvedGoal(g indicators.Goal) goalCheck {
	p := g.PlanProjection
	prev := goalCheck{Date: p.ProjectedDate, Status: indicators.OnTrack}
	switch {
	case p.Status == "FUNDED":
		prev.Status = indicators.Funded
	case p.Shortfall.IsPositive() && p.ProjectedDate == "":
		prev.Status = indicators.InsufficientData
	case p.Shortfall.IsPositive():
		prev.Status = indicators.Late
	}
	return prev
}

func reachable(status string) bool {
	switch status {
	case indicators.OnTrack, indicators.AtRisk, indicators.Ahead:
		return true
	}
	return false
}

func goalTransition(old, next goalCheck) string {
	switch {
	case old.Status == "":
		return ""
	case next.Status == indicators.Funded && old.Status != indicators.Funded:
		return "GOAL_FUNDED"
	case next.Status == indicators.InsufficientData || old.Status == indicators.InsufficientData:
		return ""
	case next.Status == indicators.NoCapacity && old.Status != indicators.NoCapacity:
		return "GOAL_NO_CAPACITY"
	case reachable(next.Status) && (old.Status == indicators.Late || old.Status == indicators.NoCapacity):
		return "GOAL_BACK_ON_TRACK"
	case next.Status == indicators.Late && (reachable(old.Status) || old.Status == indicators.Funded):
		return "GOAL_DEADLINE_MISSED"
	case next.Status != indicators.Funded && old.Status != indicators.Funded && delayedByMonth(old.Date, next.Date):
		return "GOAL_DELAYED"
	}
	return ""
}

func delayedByMonth(from, to string) bool {
	d, err := time.Parse(time.DateOnly, from)
	if err != nil || to == "" {
		return false
	}
	last := time.Date(d.Year(), d.Month()+2, 0, 0, 0, 0, 0, time.UTC)
	threshold := time.Date(last.Year(), last.Month(), min(d.Day(), last.Day()), 0, 0, 0, 0, time.UTC)
	return threshold.Year() <= 9999 && to >= threshold.Format(time.DateOnly)
}

var changeText = map[string]string{
	"TARGET_AMOUNT_CHANGED": "изменена сумма цели",
	"TARGET_DATE_CHANGED":   "изменён срок цели",
	"PRIORITY_CHANGED":      "изменён приоритет цели",
	"ALLOCATIONS_CHANGED":   "изменилась сумма накоплений",
	"DEBTS_CHANGED":         "изменились долговые обязательства",
	"OTHER_GOALS_CHANGED":   "изменилось распределение между целями",
	"INCOME_CHANGED":        "изменился доход",
	"SPENDING_CHANGED":      "изменились расходы",
	"BALANCES_CHANGED":      "изменились остатки на счетах",
	"RESERVE_CHANGED":       "изменились условия финансовой подушки",
	"BUDGET_CHANGED":        "изменились ограничения бюджета",
	"CALENDAR_CHANGED":      "изменились предстоящие поступления или расходы",
	"PERIOD_CHANGED":        "начался новый месяц",
	"DATE_CHANGED":          "изменился расчётный период",
}

func goalText(g indicators.Goal, kind, reason string) string {
	cause := changeText[reason]
	if cause == "" {
		cause = "изменились условия плана"
	}
	if kind == "GOAL_FUNDED" {
		return fmt.Sprintf("Цель «%s» достигнута. Накоплено достаточно для целевой суммы, %s.", g.Name, cause)
	}
	status := "срок сдвинулся"
	switch kind {
	case "GOAL_NO_CAPACITY":
		status = "для взносов больше нет свободных средств"
	case "GOAL_BACK_ON_TRACK":
		status = "снова можно успеть к сроку"
	case "GOAL_DEADLINE_MISSED":
		status = "к желаемому сроку средств не хватит"
	}
	text := fmt.Sprintf("Цель «%s» — %s. Причина — %s.", g.Name, status, cause)
	if date, err := time.Parse(time.DateOnly, g.Forecast.ProjectedDate); err == nil {
		text += " Ожидаемая дата — " + date.Format("02.01.2006") + "."
	}
	return text
}
