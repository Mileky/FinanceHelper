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

	"FinanceHelperBackend/internal/async"
	"FinanceHelperBackend/internal/notifications/internal/dbgen"
	"FinanceHelperBackend/internal/platform/postgres"
)

func (s *Service) RefreshAll(ctx context.Context, at time.Time) error {
	q := dbgen.New(s.pool)
	after := ""
	for {
		ids, err := sourceOwners(ctx, q, after)
		if err != nil {
			return err
		}
		if len(ids) == 0 {
			return nil
		}
		for _, owner := range ids {
			if err = s.Refresh(ctx, owner, at); err != nil {
				return err
			}
		}
		after = ids[len(ids)-1]
	}
}

func (s *Service) Refresh(ctx context.Context, owner string, at time.Time) error {
	work := postgres.NewUnitOfWork[pgx.Tx, struct{}](s.pool, bind)
	_, err := work.WithinIdempotent(ctx, func(ctx context.Context, tx pgx.Tx) (struct{}, error) {
		return struct{}{}, s.apply(ctx, tx, owner, at, nil)
	})
	return err
}

func (s *Service) Apply(ctx context.Context, tx pgx.Tx, e async.Event) error {
	return s.apply(ctx, tx, e.OwnerID, time.Time{}, &e)
}

func (s *Service) apply(ctx context.Context, tx pgx.Tx, owner string, at time.Time, e *async.Event) error {
	q := dbgen.New(tx)
	id, err := q.LockNotificationOwner(ctx, postgres.EntityID(owner))
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	cfg, err := s.readSettings(ctx, q, id)
	if err != nil {
		return err
	}
	if e == nil {
		return syncDeadlines(ctx, tx, q, id, at, cfg)
	}
	switch e.Type {
	case "calendar.occurrence.due", "calendar.occurrence.matched", "debts.installment.upcoming", "debts.installment.overdue", "debts.payment.confirmed", "planning.plan.approved":
		return syncDeadlines(ctx, tx, q, id, at, cfg)
	case "budget.threshold.changed":
		return syncBudget(ctx, q, id, cfg, postgres.EntityID(e.AggregateID), e.Data.Revision)
	case "planning.allocation.reduced":
		goal, err := q.ReductionGoal(ctx, dbgen.ReductionGoalParams{OwnerID: id, AllocationID: postgres.EntityID(e.AggregateID), Revision: e.Data.Revision})
		if errors.Is(err, pgx.ErrNoRows) {
			return async.ErrPermanent
		}
		if err != nil {
			return err
		}
		target := "/reserve"
		if goal.Valid {
			target = "/goals/" + goal.String()
		}
		if err := syncDeadlines(ctx, tx, q, id, at, cfg); err != nil {
			return err
		}
		return insert(ctx, q, id, cfg, signal{Target: target, Category: "GOALS", Kind: "ALLOCATION_REDUCED", EntityType: "ALLOCATION", EntityID: e.AggregateID,
			Detail: strconv.FormatInt(e.Data.Revision, 10), Text: "После подтверждённой операции сумма накоплений уменьшилась. Проверьте распределение средств."})
	default:
		return async.ErrPermanent
	}
}

func syncDeadlines(ctx context.Context, tx pgx.Tx, q *dbgen.Queries, owner pgtype.UUID, at time.Time, cfg Settings) error {
	clock, err := q.AdvanceDeadlineClock(ctx, dbgen.AdvanceDeadlineClockParams{OwnerID: owner, AtTime: timestamp(at)})
	if err != nil {
		return err
	}
	if err := syncGoalForecasts(ctx, tx, q, owner, clock.Time, cfg); err != nil {
		return err
	}
	signals, err := sourceSignals(ctx, q, owner.String(), clock.Time, cfg.LeadDays)
	if err != nil {
		return err
	}
	return replace(ctx, q, dbgen.OpenSignalsParams{OwnerID: owner, EntityTypes: []string{"OCCURRENCE", "GOAL", "PLAN"}}, cfg, signals)
}

func syncBudget(ctx context.Context, q *dbgen.Queries, owner pgtype.UUID, cfg Settings, budget pgtype.UUID, revision int64) error {
	rows, err := q.CurrentThresholds(ctx, dbgen.CurrentThresholdsParams{OwnerID: owner, BudgetID: budget, Revision: revision})
	if err != nil {
		return err
	}
	if budget.Valid && len(rows) == 0 {
		return async.ErrPermanent
	}
	var signals []signal
	for _, row := range rows {
		signals, err = appendThresholds(signals, row)
		if err != nil {
			return err
		}
	}
	return replace(ctx, q, dbgen.OpenSignalsParams{OwnerID: owner, EntityTypes: []string{"BUDGET"}, Resource: budget}, cfg, signals)
}

func appendThresholds(signals []signal, row dbgen.CurrentThresholdsRow) ([]signal, error) {
	var levels, labels map[string]string
	if err := json.Unmarshal(row.Levels, &levels); err != nil {
		return nil, err
	}
	if err := json.Unmarshal(row.Labels, &labels); err != nil {
		return nil, err
	}
	for key, level := range levels {
		subject := "Лимит категории"
		if key == "total" {
			subject = "Общий лимит бюджета"
		} else if label := labels[key]; label != "" {
			subject += " «" + label + "»"
		}
		var status string
		switch level {
		case "NEAR_LIMIT":
			status = "почти исчерпан"
		case "REACHED":
			status = "достигнут"
		case "EXCEEDED":
			status = "превышен"
		default:
			return nil, async.ErrPermanent
		}
		signals = append(signals, signal{Category: "BUDGET", Kind: level, EntityType: "BUDGET", EntityID: row.BudgetID.String(), Detail: key, Target: "/budgets/" + row.YearMonth.Time.Format("2006-01"),
			Text: fmt.Sprintf("%s за %s %s.", subject, row.YearMonth.Time.Format("2006-01"), status)})
	}
	return signals, nil
}

type key struct{ category, resource, id, detail string }

func replace(ctx context.Context, q *dbgen.Queries, scope dbgen.OpenSignalsParams, cfg Settings, next []signal) error {
	old, err := q.OpenSignals(ctx, scope)
	if err != nil {
		return err
	}
	wanted := make(map[key]signal, len(next))
	for _, v := range next {
		if cfg.Channels[v.Category].InApp {
			wanted[key{v.Category, v.EntityType, v.EntityID, v.Detail}] = v
		}
	}
	var closeIDs []pgtype.UUID
	for _, n := range old {
		k := key{n.Category, n.EntityType, n.EntityID.String(), n.Detail}
		if v, ok := wanted[k]; ok && v.Kind == n.Kind {
			delete(wanted, k)
		} else {
			closeIDs = append(closeIDs, n.ID)
		}
	}
	if len(closeIDs) > 0 {
		if err = q.CloseSignals(ctx, dbgen.CloseSignalsParams{OwnerID: scope.OwnerID, Ids: closeIDs}); err != nil {
			return err
		}
	}
	for _, v := range wanted {
		if err = insert(ctx, q, scope.OwnerID, cfg, v); err != nil {
			return err
		}
	}
	return nil
}

func insert(ctx context.Context, q *dbgen.Queries, owner pgtype.UUID, cfg Settings, v signal) error {
	channel := cfg.Channels[v.Category]
	if !channel.InApp {
		return nil
	}
	id, err := q.AddNotification(ctx, dbgen.AddNotificationParams{
		OwnerID: owner, Category: v.Category, Kind: v.Kind, EntityType: v.EntityType, EntityID: postgres.EntityID(v.EntityID), Detail: v.Detail, Target: v.Target, Message: v.Text,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil
	}
	if err != nil || !channel.Push {
		return err
	}
	return q.QueuePush(ctx, dbgen.QueuePushParams{OwnerID: owner, NotificationID: id})
}
