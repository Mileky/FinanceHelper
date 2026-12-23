package calendardb

import (
	"context"
	"encoding/json"
	"time"

	"FinanceHelperBackend/internal/calendar/application"
	"FinanceHelperBackend/internal/calendar/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

func occurrence(row dbgen.OccurrencesRow) (application.Occurrence, error) {
	o := row.ScheduledOccurrence
	planned, err := financedb.MoneyFromNumeric(o.PlannedAmount)
	if err != nil {
		return application.Occurrence{}, err
	}
	paid, err := financedb.MoneyFromNumeric(o.PaidAmount)
	if err != nil {
		return application.Occurrence{}, err
	}
	remaining, err := planned.Sub(paid)
	if err != nil {
		return application.Occurrence{}, err
	}
	v := application.Occurrence{
		ID: o.ID.String(), Revision: o.Revision, RecurrenceID: o.RecurrenceRuleID.String(), RuleVersion: o.RuleVersion.Int64,
		Kind: o.Kind, Direction: o.Direction, Name: o.Name, Timezone: o.Timezone, DueDate: format(o.DueDate), AmountMode: o.AmountMode,
		PlannedAmount: planned, PaidAmount: paid, RemainingAmount: remaining, Status: row.Status, AccountID: o.AccountID.String(),
		DebtID: o.DebtID.String(), DebtInstallmentID: o.DebtInstallmentID.String(), GoalID: o.GoalID.String(), SavingsID: o.SavingsID.String(),
	}
	if o.SystemCode.Valid || o.UserCategoryID.Valid {
		v.Category = &daily.CategoryRef{SystemCode: o.SystemCode.String, UserCategoryID: o.UserCategoryID.String()}
	}
	if err := json.Unmarshal(row.Matches, &v.Matches); err != nil {
		return application.Occurrence{}, err
	}
	return v, nil
}

func (s *Store) Read(ctx context.Context, owner, id string, at time.Time, lock bool) (application.Occurrence, error) {
	if !ledger.ValidID(id) {
		return application.Occurrence{}, daily.ErrInvalid
	}
	uid, oid := platformdb.EntityID(owner), platformdb.EntityID(id)
	if lock {
		if _, err := s.q.LockOccurrence(ctx, dbgen.LockOccurrenceParams{OwnerID: uid, ID: oid}); err != nil {
			return application.Occurrence{}, dbError(err)
		}
	}
	return s.one(ctx, dbgen.OccurrencesParams{OwnerID: uid, OccurrenceID: oid, AtTime: timestamp(at), MaxRows: 1})
}

func (s *Store) one(ctx context.Context, args dbgen.OccurrencesParams) (application.Occurrence, error) {
	rows, err := s.q.Occurrences(ctx, args)
	if err != nil {
		return application.Occurrence{}, dbError(err)
	}
	if len(rows) == 0 {
		return application.Occurrence{}, daily.ErrNotFound
	}
	return occurrence(rows[0])
}

func (s *Store) List(ctx context.Context, owner string, f application.Filter, at time.Time) ([]application.Occurrence, error) {
	args := dbgen.OccurrencesParams{
		OwnerID: platformdb.EntityID(owner), AtTime: timestamp(at), StartDate: date(f.From), EndDate: date(f.To),
		Kind: text(f.Kind), Direction: text(f.Direction), StatusFilter: text(f.Status), AccountID: platformdb.EntityID(f.AccountID),
		RuleID: platformdb.EntityID(f.RecurrenceID), DebtID: platformdb.EntityID(f.DebtID), GoalID: platformdb.EntityID(f.GoalID), MaxRows: int32(f.Limit + 1),
	}
	if f.Cursor != "" {
		d, id, ok := daily.ParseCursor(f.Cursor)
		if !ok {
			return nil, daily.ErrInvalid
		}
		args.CursorDate, args.CursorID = date(d), platformdb.EntityID(id)
	}
	rows, err := s.q.Occurrences(ctx, args)
	if err != nil {
		return nil, dbError(err)
	}
	result := make([]application.Occurrence, len(rows))
	for i, row := range rows {
		result[i], err = occurrence(row)
		if err != nil {
			return nil, err
		}
	}
	return result, nil
}

func (s *Store) Attach(ctx context.Context, owner, id, operationID, correlationID string) error {
	return dbError(s.q.Attach(ctx, dbgen.AttachParams{OwnerID: platformdb.EntityID(owner), OccurrenceID: platformdb.EntityID(id),
		OperationID: platformdb.EntityID(operationID), CorrelationID: platformdb.EntityID(correlationID)}))
}

func (s *Store) Detach(ctx context.Context, owner, id, operationID string, at time.Time) (application.Occurrence, error) {
	args := dbgen.DetachParams{OwnerID: platformdb.EntityID(owner), OccurrenceID: platformdb.EntityID(id), OperationID: platformdb.EntityID(operationID)}
	if err := changed(s.q.Detach(ctx, args)); err != nil {
		return application.Occurrence{}, err
	}
	return s.one(ctx, dbgen.OccurrencesParams{
		OwnerID: args.OwnerID, OccurrenceID: args.OccurrenceID, AtTime: timestamp(at), MaxRows: 1, UnmatchReceipt: true,
	})
}

func (s *Store) Skip(ctx context.Context, owner, id string) error {
	return changed(s.q.Skip(ctx, dbgen.SkipParams{OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(id)}))
}

func (s *Store) Adjust(ctx context.Context, owner, id string, amount money.Money) error {
	return changed(s.q.Adjust(ctx, dbgen.AdjustParams{OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(id), PlannedAmount: financedb.MoneyToNumeric(amount)}))
}
