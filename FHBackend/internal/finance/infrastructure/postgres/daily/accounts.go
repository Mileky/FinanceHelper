package dailydb

import (
	"context"
	"fmt"
	"time"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	"FinanceHelperBackend/internal/finance/infrastructure/postgres/daily/internal/dbgen"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
	"github.com/jackc/pgx/v5/pgtype"
)

var _ daily.AccountStore = (*Store)(nil)

func accountFromRow(row dbgen.FinancialAccount, amount, reserved pgtype.Numeric, balanceVersion int64) (daily.Account, error) {
	opening, err := financedb.MoneyFromNumeric(row.OpeningBalance)
	if err != nil {
		return daily.Account{}, fmt.Errorf("decode account opening balance: %w", err)
	}
	balance, err := financedb.MoneyFromNumeric(amount)
	if err != nil {
		return daily.Account{}, fmt.Errorf("decode account balance: %w", err)
	}
	changes := balanceVersion - 1
	if !opening.IsZero() {
		changes--
	}
	a := daily.Account{
		ID: row.ID.String(), Name: row.Name, Kind: row.Kind,
		OpeningDate: row.OpeningDate.Time.Format(time.DateOnly), OpeningBalance: opening,
		LedgerAccountID: row.LedgerAccountID.String(), Archived: row.ArchivedAt.Valid,
		Revision: row.Revision + changes, Balance: balance,
		Negative: !balance.IsZero() && !balance.IsPositive(),
	}
	claims, err := financedb.MoneyFromNumeric(reserved)
	if err != nil {
		return daily.Account{}, fmt.Errorf("decode account reservations: %w", err)
	}
	if balance.IsPositive() {
		a.Reserved = claims
		if claims.Compare(balance) > 0 {
			a.Reserved = balance
		}
		a.Available, err = balance.Sub(a.Reserved)
		if err != nil {
			return daily.Account{}, err
		}
	}
	return a, nil
}

func (s *Store) GetAccount(ctx context.Context, owner, id string) (daily.Account, error) {
	rows, err := s.q.FinancialAccountsByID(ctx, dbgen.FinancialAccountsByIDParams{
		OwnerID: platformdb.EntityID(owner), Ids: []pgtype.UUID{platformdb.EntityID(id)},
	})
	if err != nil {
		return daily.Account{}, dbError(err)
	}
	if len(rows) == 0 {
		return daily.Account{}, daily.ErrNotFound
	}
	r := rows[0]
	return accountFromRow(r.FinancialAccount, r.NormalBalance, r.Reserved, r.BalanceVersion)
}

func (s *Store) ListAccounts(ctx context.Context, owner string, f daily.Filter) (daily.Page[daily.Account], error) {
	var page daily.Page[daily.Account]
	size, err := f.PageSize()
	if err != nil {
		return page, err
	}
	rows, err := s.q.ListFinancialAccounts(ctx, dbgen.ListFinancialAccountsParams{
		OwnerID: platformdb.EntityID(owner), IncludeArchived: f.IncludeArchived,
		AfterID: platformdb.EntityID(f.Cursor), Kind: pgtype.Text{String: f.Kind, Valid: f.Kind != ""},
		PageSize: int32(size + 1),
	})
	if err != nil {
		return page, dbError(err)
	}
	if len(rows) > size {
		rows = rows[:size]
		page.Pagination = daily.Pagination{NextCursor: rows[size-1].FinancialAccount.ID.String(), HasMore: true}
	}
	page.Items = make([]daily.Account, len(rows))
	for i, r := range rows {
		page.Items[i], err = accountFromRow(r.FinancialAccount, r.NormalBalance, r.Reserved, r.BalanceVersion)
		if err != nil {
			return daily.Page[daily.Account]{}, err
		}
	}
	return page, nil
}

func (s *Store) LockAccounts(ctx context.Context, owner string, ids []string) (map[string]daily.Account, error) {
	keys := make([]pgtype.UUID, 0, len(ids))
	seen := make(map[string]bool, len(ids))
	for _, id := range ids {
		if !ledger.ValidID(id) {
			return nil, daily.ErrInvalid
		}
		if !seen[id] {
			keys = append(keys, platformdb.EntityID(id))
			seen[id] = true
		}
	}
	uid := platformdb.EntityID(owner)
	locked, err := s.q.LockFinancialAccounts(ctx, dbgen.LockFinancialAccountsParams{OwnerID: uid, Ids: keys})
	if err != nil {
		return nil, dbError(err)
	}
	if len(locked) != len(keys) {
		return nil, daily.ErrNotFound
	}
	rows, err := s.q.FinancialAccountsByID(ctx, dbgen.FinancialAccountsByIDParams{OwnerID: uid, Ids: locked})
	if err != nil {
		return nil, dbError(err)
	}
	if len(rows) != len(locked) {
		return nil, daily.ErrConflict
	}
	result := make(map[string]daily.Account, len(rows))
	for _, r := range rows {
		a, err := accountFromRow(r.FinancialAccount, r.NormalBalance, r.Reserved, r.BalanceVersion)
		if err != nil {
			return nil, err
		}
		result[a.ID] = a
	}
	return result, nil
}

func (s *Store) InsertAccount(ctx context.Context, owner string, a daily.Account) error {
	err := s.q.CreateFinancialAccount(ctx, dbgen.CreateFinancialAccountParams{
		ID: platformdb.EntityID(a.ID), OwnerID: platformdb.EntityID(owner), Name: a.Name, Kind: a.Kind,
		OpeningDate: date(a.OpeningDate), OpeningBalance: financedb.MoneyToNumeric(a.OpeningBalance),
		LedgerAccountID: platformdb.EntityID(a.LedgerAccountID),
	})
	if err != nil {
		return dbError(err)
	}
	return nil
}

func (s *Store) EditAccount(ctx context.Context, owner, id, name, kind string) error {
	n, err := s.q.EditFinancialAccount(ctx, dbgen.EditFinancialAccountParams{
		OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(id), Name: name, Kind: kind,
	})
	if err != nil {
		return dbError(err)
	}
	if n != 1 {
		return daily.ErrConflict
	}
	return nil
}

func (s *Store) ArchiveAccount(ctx context.Context, owner, id string) error {
	n, err := s.q.ArchiveFinancialAccount(ctx, dbgen.ArchiveFinancialAccountParams{OwnerID: platformdb.EntityID(owner), ID: platformdb.EntityID(id)})
	if err != nil {
		return dbError(err)
	}
	if n != 1 {
		return daily.ErrConflict
	}
	return nil
}

func (s *Store) ArchiveLinks(ctx context.Context, owner, id string, at time.Time) ([]daily.AccountLink, error) {
	rows, err := s.q.AccountArchiveLinks(ctx, dbgen.AccountArchiveLinksParams{
		OwnerID: platformdb.EntityID(owner), AccountID: platformdb.EntityID(id), ArchiveAt: pgtype.Timestamptz{Time: at, Valid: true},
	})
	if err != nil {
		return nil, dbError(err)
	}
	links := make([]daily.AccountLink, len(rows))
	for i, r := range rows {
		links[i] = daily.AccountLink{Kind: r.Kind, ID: r.LinkID.String(), Revision: r.Revision}
	}
	return links, nil
}
