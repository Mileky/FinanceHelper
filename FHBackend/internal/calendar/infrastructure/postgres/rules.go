package calendardb

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/calendar/application"
	"FinanceHelperBackend/internal/calendar/domain"
	"FinanceHelperBackend/internal/calendar/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/finance/application/daily"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

func rule(row dbgen.RecurrenceRule) (application.Rule, error) {
	amount, err := financedb.MoneyFromNumeric(row.Amount)
	if err != nil {
		return application.Rule{}, err
	}
	return application.Rule{
		ID: row.ID.String(), Revision: row.Version, Status: row.Status, EffectiveFrom: format(row.EffectiveFrom),
		RuleSpec: application.RuleSpec{
			Schedule:  domain.Schedule{Frequency: row.Frequency, Interval: int(row.IntervalCount), StartDate: format(row.StartDate), EndDate: format(row.EndDate)},
			Direction: row.Direction, Name: row.Name, Timezone: row.Timezone,
			AmountMode: row.AmountMode, Amount: amount, AccountID: row.AccountID.String(),
			Category: daily.CategoryRef{SystemCode: row.SystemCode.String, UserCategoryID: row.UserCategoryID.String()},
		},
	}, nil
}

func (s *Store) LockRule(ctx context.Context, owner, id string) error {
	return s.q.LockRule(ctx, owner+":"+id)
}

func (s *Store) Rule(ctx context.Context, owner, id string) (application.Rule, error) {
	row, err := s.q.Rule(ctx, dbgen.RuleParams{OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(id)})
	if err != nil {
		return application.Rule{}, dbError(err)
	}
	return rule(row)
}

func (s *Store) Rules(ctx context.Context, owner string, f application.Filter) ([]application.Rule, error) {
	rows, err := s.q.ListRules(ctx, dbgen.ListRulesParams{
		OwnerID: platformdb.EntityID(owner), AfterID: platformdb.EntityID(f.Cursor), Direction: text(f.Direction), RuleStatus: text(f.Status),
		AccountID: platformdb.EntityID(f.AccountID), MaxRows: int32(f.Limit + 1),
	})
	if err != nil {
		return nil, dbError(err)
	}
	result := make([]application.Rule, len(rows))
	for i, r := range rows {
		result[i], err = rule(r)
		if err != nil {
			return nil, err
		}
	}
	return result, nil
}

func (s *Store) SaveRule(ctx context.Context, owner string, r application.Rule) error {
	if r.Validate() != nil {
		return daily.ErrInvalid
	}
	params := dbgen.SaveRuleParams{
		OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(r.ID), Version: r.Revision, EffectiveFrom: date(r.EffectiveFrom),
		Status: r.Status, Name: r.Name, Direction: r.Direction, Frequency: r.Frequency, IntervalCount: int32(r.Interval),
		StartDate: date(r.StartDate), EndDate: date(r.EndDate), Timezone: r.Timezone,
		AmountMode: r.AmountMode, Amount: financedb.MoneyToNumeric(r.Amount), AccountID: platformdb.EntityID(r.AccountID),
		SystemCode: text(r.Category.SystemCode), UserCategoryID: platformdb.EntityID(r.Category.UserCategoryID),
	}
	if err := s.q.SaveRule(ctx, params); err != nil {
		return dbError(err)
	}
	if r.Revision == 1 {
		return nil
	}
	if err := s.q.LockRuleDates(ctx, dbgen.LockRuleDatesParams{
		OwnerID: params.OwnerID, RecurrenceRuleID: params.ID, DueDate: params.EffectiveFrom,
	}); err != nil {
		return dbError(err)
	}
	return dbError(s.q.SupersedeDates(ctx, dbgen.SupersedeDatesParams{
		OwnerID: params.OwnerID, RecurrenceRuleID: params.ID, RuleVersion: pgtype.Int8{Int64: r.Revision, Valid: true},
		DueDate: params.EffectiveFrom, Cancelled: r.Status == "CANCELLED",
	}))
}

func (s *Store) AddDates(ctx context.Context, owner string, r application.Rule, dates []string) error {
	if len(dates) == 0 {
		return nil
	}
	days := make([]pgtype.Date, len(dates))
	for i, d := range dates {
		days[i] = date(d)
		if !days[i].Valid {
			return daily.ErrInvalid
		}
	}
	return dbError(s.q.AddDates(ctx, dbgen.AddDatesParams{
		OwnerID: platformdb.EntityID(owner), RuleID: platformdb.EntityID(r.ID), RuleVersion: r.Revision, Dates: days,
	}))
}

func (s *Store) Schedules(ctx context.Context, owner string) ([]application.ScheduleRow, error) {
	rows, err := s.q.Schedules(ctx, platformdb.EntityID(owner))
	if err != nil {
		return nil, dbError(err)
	}
	result := make([]application.ScheduleRow, len(rows))
	for i, row := range rows {
		r, err := rule(row.RecurrenceRule)
		if err != nil {
			return nil, err
		}
		result[i] = application.ScheduleRow{OwnerID: row.RecurrenceRule.OwnerID.String(), Rule: r, GeneratedThrough: format(row.GeneratedThrough)}
	}
	return result, nil
}

func (s *Store) EmitDue(ctx context.Context, owner string, at time.Time) error {
	if at.IsZero() {
		return daily.ErrInvalid
	}
	return dbError(s.q.EmitDue(ctx, dbgen.EmitDueParams{OwnerID: platformdb.EntityID(owner), AtTime: timestamp(at)}))
}
