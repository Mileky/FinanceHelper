package dailydb

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"

	"FinanceHelperBackend/internal/finance/application/daily"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	"FinanceHelperBackend/internal/finance/infrastructure/postgres/daily/internal/dbgen"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
	"FinanceHelperBackend/internal/platform/validation"
)

func (s *Store) ListAccountMovements(ctx context.Context, owner string, a daily.Account, f daily.Filter) (daily.Page[daily.AccountMovement], error) {
	var page daily.Page[daily.AccountMovement]
	size, err := f.PageSize()
	if err != nil {
		return page, err
	}
	params := dbgen.ListAccountMovementsParams{
		OwnerID: platformdb.EntityID(owner), LedgerAccountID: platformdb.EntityID(a.LedgerAccountID), PageSize: int32(size + 1),
	}
	if f.Cursor != "" {
		params.CursorID = platformdb.EntityID(f.Cursor)
		cursor, err := s.q.AccountMovementCursor(ctx, dbgen.AccountMovementCursorParams{
			OwnerID: params.OwnerID, LedgerAccountID: params.LedgerAccountID, EntryID: params.CursorID,
		})
		if errors.Is(err, pgx.ErrNoRows) {
			return page, validation.Field(daily.ErrInvalid, "cursor", validation.Invalid)
		}
		if err != nil {
			return page, dbError(err)
		}
		params.CursorDate, params.CursorSequence = cursor.BusinessDate, cursor.Sequence.Int64
	}
	rows, err := s.q.ListAccountMovements(ctx, params)
	if err != nil {
		return page, dbError(err)
	}
	if len(rows) > size {
		rows = rows[:size]
		page.Pagination = daily.Pagination{NextCursor: rows[size-1].ID.String(), HasMore: true}
	}
	page.Items = make([]daily.AccountMovement, len(rows))
	for i, r := range rows {
		amount, err := financedb.MoneyFromNumeric(r.Amount)
		if err != nil {
			return daily.Page[daily.AccountMovement]{}, err
		}
		page.Items[i] = daily.AccountMovement{
			ID: r.ID.String(), AccountID: a.ID, LedgerTransactionID: r.LedgerTransactionID.String(),
			Amount: amount, BusinessDate: r.BusinessDate.Time.Format(time.DateOnly), PostedAt: r.PostedAt.Time.UTC(),
			Kind: r.Kind, SourceKind: r.SourceKind, SourceID: r.SourceID.String(), DebtID: r.DebtID.String(),
			ReversesTransactionID: r.ReversesTransactionID.String(), ReplacesTransactionID: r.ReplacesTransactionID.String(),
		}
	}
	return page, nil
}
