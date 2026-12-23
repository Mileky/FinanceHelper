package dailydb

import (
	"context"
	"encoding/json"
	"errors"
	"strconv"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	"FinanceHelperBackend/internal/finance/infrastructure/postgres/daily/internal/dbgen"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
	"FinanceHelperBackend/internal/platform/validation"
)

func (s *Store) Details(ctx context.Context, owner, id string) (daily.Operation, error) {
	r, err := s.q.OperationDetails(ctx, dbgen.OperationDetailsParams{OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(id)})
	if errors.Is(err, pgx.ErrNoRows) {
		raw, readErr := s.q.DebtOperation(ctx, dbgen.DebtOperationParams{OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(id)})
		if readErr != nil {
			return daily.Operation{}, dbError(readErr)
		}
		var op daily.Operation
		if err := json.Unmarshal(raw, &op); err != nil {
			return daily.Operation{}, err
		}
		return op, nil
	}
	if err != nil {
		return daily.Operation{}, dbError(err)
	}
	var op daily.Operation
	if err := json.Unmarshal(r.AfterJson, &op); err != nil {
		return daily.Operation{}, err
	}
	if r.OccurrenceID.Valid {
		op.OccurrenceID = r.OccurrenceID.String()
	}
	for _, account := range []struct {
		id      string
		balance pgtype.Numeric
	}{
		{op.AccountID, r.NormalBalance}, {op.TargetAccountID, r.TargetBalance},
	} {
		if account.id == "" {
			continue
		}
		m, err := financedb.MoneyFromNumeric(account.balance)
		if err != nil {
			return daily.Operation{}, err
		}
		op.Balances = append(op.Balances, daily.Balance{AccountID: account.id, Balance: m, Negative: m.Kopecks() < 0})
	}
	if op.Kind == daily.Expense {
		var amounts map[string]money.Money
		if err := json.Unmarshal(r.Refunded, &amounts); err != nil {
			return daily.Operation{}, err
		}
		for i, a := range op.Allocations {
			amount := amounts[a.ID]
			op.Allocations[i].Refunded = &amount
		}
	}
	return op, nil
}

func (s *Store) GetOperation(ctx context.Context, owner, id string, lock bool) (daily.Operation, error) {
	uid, opID := platformdb.EntityID(owner), platformdb.EntityID(id)
	if lock {
		if _, err := s.q.LockOperation(ctx, dbgen.LockOperationParams{OwnerID: uid, ID: opID}); err != nil {
			return daily.Operation{}, dbError(err)
		}
	}
	r, err := s.q.OperationByID(ctx, dbgen.OperationByIDParams{OwnerID: uid, ID: opID})
	if err != nil {
		return daily.Operation{}, dbError(err)
	}
	var op daily.Operation
	if err := json.Unmarshal(r.AfterJson, &op); err != nil {
		return daily.Operation{}, err
	}
	op.TransactionID = r.LedgerTransactionID.String()
	return op, nil
}

func (s *Store) SaveOperation(ctx context.Context, owner, commandID, action string, before *daily.Operation, op daily.Operation) error {
	uid, opID, txID := platformdb.EntityID(owner), platformdb.EntityID(op.ID), platformdb.EntityID(op.TransactionID)
	start := op.BusinessDate
	if before == nil {
		err := s.q.CreateOperation(ctx, dbgen.CreateOperationParams{
			OwnerID: uid, ID: opID, Kind: op.Kind, AccountID: platformdb.EntityID(op.AccountID), TargetAccountID: platformdb.EntityID(op.TargetAccountID),
			PurchaseID: platformdb.EntityID(op.PurchaseID), BusinessDate: date(op.BusinessDate), Amount: financedb.MoneyToNumeric(op.Amount),
			Description: op.Description, Merchant: op.Merchant, Mcc: op.MCC, LedgerTransactionID: txID, Source: op.Source,
		})
		if err != nil {
			return dbError(err)
		}
	} else {
		start = min(start, before.BusinessDate)
		n, err := s.q.ReviseOperation(ctx, dbgen.ReviseOperationParams{
			OwnerID: uid, ID: opID, AccountID: platformdb.EntityID(op.AccountID), TargetAccountID: platformdb.EntityID(op.TargetAccountID),
			BusinessDate: date(op.BusinessDate), Amount: financedb.MoneyToNumeric(op.Amount), Description: op.Description,
			Merchant: op.Merchant, Mcc: op.MCC, LedgerTransactionID: txID, Deleted: op.Deleted, ExpectedRevision: before.Revision,
		})
		if err != nil {
			return dbError(err)
		}
		if n != 1 {
			return daily.ErrConflict
		}
	}
	snapshot, err := json.Marshal(op)
	if err != nil {
		return err
	}
	err = s.q.SaveRevision(ctx, dbgen.SaveRevisionParams{
		OwnerID: uid, OperationID: opID, Revision: op.Revision, CommandID: platformdb.EntityID(commandID),
		Action: action, AfterJson: snapshot, LedgerTransactionID: txID,
	})
	if err != nil {
		return dbError(err)
	}
	for _, a := range op.Allocations {
		err := s.q.SaveAllocation(ctx, dbgen.SaveAllocationParams{
			OwnerID: uid, OperationID: opID, Revision: op.Revision, ID: platformdb.EntityID(a.ID), UserCategoryID: platformdb.EntityID(a.Category.UserCategoryID),
			SystemCode: a.Category.SystemCode, Label: a.Category.Label, DefaultNecessity: a.Category.DefaultNecessity,
			Necessity: a.Necessity, Amount: financedb.MoneyToNumeric(a.Amount),
			PurchaseID: platformdb.EntityID(op.PurchaseID), OriginalAllocationID: platformdb.EntityID(a.OriginalAllocationID),
		})
		if err != nil {
			return dbError(err)
		}
	}
	return dbError(s.q.InvalidateDaily(ctx, dbgen.InvalidateDailyParams{
		OwnerID: uid, OperationID: opID, Revision: op.Revision, CommandID: platformdb.EntityID(commandID), EventType: action, AffectedFrom: date(start),
	}))
}

func (s *Store) Refunded(ctx context.Context, owner, purchaseID string) (map[string]money.Money, error) {
	rows, err := s.q.RefundedParts(ctx, dbgen.RefundedPartsParams{OwnerID: platformdb.EntityID(owner), PurchaseID: platformdb.EntityID(purchaseID)})
	if err != nil {
		return nil, err
	}
	used := make(map[string]money.Money, len(rows))
	for _, r := range rows {
		v, err := financedb.MoneyFromNumeric(r.Amount)
		if err != nil {
			return nil, err
		}
		used[r.OriginalAllocationID.String()] = v
	}
	return used, nil
}

func (s *Store) Revisions(ctx context.Context, owner, id string, f daily.Filter) (daily.Page[daily.Revision], error) {
	var page daily.Page[daily.Revision]
	limit, err := f.PageSize()
	if err != nil {
		return page, err
	}
	args := dbgen.OperationHistoryParams{OwnerID: platformdb.EntityID(owner), OperationID: platformdb.EntityID(id), PageSize: int32(limit + 1)}
	if f.Cursor != "" {
		n, err := strconv.ParseInt(f.Cursor, 10, 64)
		if err != nil || n < 1 || strconv.FormatInt(n, 10) != f.Cursor {
			return page, validation.Field(daily.ErrInvalid, "cursor", validation.Invalid)
		}
		args.BeforeRevision = pgtype.Int8{Int64: n, Valid: true}
	}
	rows, err := s.q.OperationHistory(ctx, args)
	if err != nil {
		return page, err
	}
	if len(rows) > limit {
		page.Pagination = daily.Pagination{HasMore: true, NextCursor: strconv.FormatInt(rows[limit-1].Revision, 10)}
		rows = rows[:limit]
	}
	page.Items = make([]daily.Revision, len(rows))
	for i, r := range rows {
		item := daily.Revision{Revision: r.Revision, ActorID: r.ActorID.String(), Action: r.Action, ChangedAt: r.ChangedAt.Time.UTC()}
		if err := json.Unmarshal(r.AfterJson, &item.After); err != nil {
			return page, err
		}
		if r.BeforeJson != nil {
			if err := json.Unmarshal(r.BeforeJson, &item.Before); err != nil {
				return page, err
			}
		}
		page.Items[i] = item
	}
	return page, nil
}

func searchParams(owner string, f daily.OperationFilter) dbgen.SearchOperationsParams {
	args := dbgen.SearchOperationsParams{
		OwnerID: platformdb.EntityID(owner), AccountID: platformdb.EntityID(f.AccountID), UserCategoryID: platformdb.EntityID(f.UserCategoryID),
		PurchaseID:  platformdb.EntityID(f.PurchaseID),
		SystemCode:  pgtype.Text{String: f.SystemCode, Valid: f.SystemCode != ""},
		Kind:        pgtype.Text{String: f.Kind, Valid: f.Kind != ""},
		FilterParts: f.SystemCode != "" || f.UserCategoryID != "" || f.Necessity != nil,
		FromDate:    date(f.From), ToDate: date(f.To), Search: f.Query,
	}
	if f.Necessity != nil {
		args.Necessity = pgtype.Bool{Bool: *f.Necessity, Valid: true}
	}
	return args
}

func (s *Store) ListOperations(ctx context.Context, owner string, f daily.OperationFilter) (daily.Page[daily.Operation], error) {
	var page daily.Page[daily.Operation]
	limit, err := f.PageSize()
	if err != nil {
		return page, err
	}
	args := searchParams(owner, f)
	args.PageSize = int32(limit + 1)
	if f.Cursor != "" {
		d, id, ok := daily.ParseCursor(f.Cursor)
		if !ok {
			return page, validation.Field(daily.ErrInvalid, "cursor", validation.Invalid)
		}
		args.CursorDate, args.CursorID = date(d), platformdb.EntityID(id)
	}
	rows, err := s.q.SearchOperations(ctx, args)
	if err != nil {
		return page, err
	}
	if len(rows) > limit {
		last := rows[limit-1]
		page.Pagination = daily.Pagination{HasMore: true, NextCursor: daily.Cursor(last.BusinessDate.Time, last.ID.String())}
		rows = rows[:limit]
	}
	page.Items = make([]daily.Operation, len(rows))
	for i, row := range rows {
		if err := json.Unmarshal(row.Snapshot, &page.Items[i]); err != nil {
			return page, err
		}
		if row.OccurrenceID.Valid {
			page.Items[i].OccurrenceID = row.OccurrenceID.String()
		}
	}
	return page, nil
}

func (s *Store) Summary(ctx context.Context, owner string, f daily.OperationFilter) (daily.Totals, error) {
	args := searchParams(owner, f)
	args.Totals = true
	rows, err := s.q.SearchOperations(ctx, args)
	if err != nil {
		return daily.Totals{}, err
	}
	if len(rows) != 1 {
		return daily.Totals{}, daily.ErrConflict
	}
	var result daily.Totals
	if result.Income, err = financedb.MoneyFromNumeric(rows[0].Income); err != nil {
		return daily.Totals{}, err
	}
	if result.Expenses, err = financedb.MoneyFromNumeric(rows[0].Expenses); err != nil {
		return daily.Totals{}, err
	}
	if result.Refunds, err = financedb.MoneyFromNumeric(rows[0].Refunds); err != nil {
		return daily.Totals{}, err
	}
	result.NetExpenses, err = result.Expenses.Sub(result.Refunds)
	return result, err
}
