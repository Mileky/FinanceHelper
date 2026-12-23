package postgres

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/finance/application"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/finance/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/identity"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

type Reader struct {
	queries *dbgen.Queries
}

func NewReader(pool *pgxpool.Pool) *Reader {
	return &Reader{queries: dbgen.New(pool)}
}

func (r *Reader) Balance(ctx context.Context, p identity.Principal, accountID string) (money.Money, error) {
	return r.balance(
		ctx,
		p,
		accountID,
		dbgen.ReadLedgerBalanceParams{},
	)
}

func (r *Reader) Historical(
	ctx context.Context,
	p identity.Principal,
	accountID, businessDate string,
	knownAt *time.Time,
) (money.Money, error) {
	if !ledger.ValidDate(businessDate) {
		return money.Money{}, application.ErrInvalidInput
	}
	date, _ := time.Parse(time.DateOnly, businessDate)
	params := dbgen.ReadLedgerBalanceParams{BusinessDate: pgtype.Date{Time: date, Valid: true}}
	if knownAt != nil {
		if knownAt.IsZero() || knownAt.Year() < 1 || knownAt.Year() > 9999 {
			return money.Money{}, application.ErrInvalidInput
		}
		params.KnownAt = pgtype.Timestamptz{Time: knownAt.UTC(), Valid: true}
	}
	return r.balance(
		ctx,
		p,
		accountID,
		params,
	)
}

func (r *Reader) balance(
	ctx context.Context,
	p identity.Principal,
	accountID string,
	params dbgen.ReadLedgerBalanceParams,
) (money.Money, error) {
	params.OwnerID = platformdb.EntityID(p.UserID)
	params.SessionID = platformdb.EntityID(p.SessionID)
	if !params.OwnerID.Valid || !params.SessionID.Valid {
		return money.Money{}, application.ErrUnauthorized
	}
	params.AccountID = platformdb.EntityID(accountID)
	if !params.AccountID.Valid {
		return money.Money{}, application.ErrInvalidInput
	}
	row, err := r.queries.ReadLedgerBalance(ctx, params)
	if err != nil {
		return money.Money{}, fmt.Errorf("read ledger balance: %w", err)
	}
	if !row.Authorized {
		return money.Money{}, application.ErrUnauthorized
	}
	if !row.AccountFound {
		return money.Money{}, application.ErrNotFound
	}
	if !row.Amount.Valid {
		return money.Money{}, errors.New("missing ledger balance projection")
	}
	return MoneyFromNumeric(row.Amount)
}

type LedgerIssue struct {
	Kind string `json:"kind"`
	ID   string `json:"id"`
}

func (r *Reader) Reconcile(ctx context.Context) ([]LedgerIssue, error) {
	rows, err := r.queries.ReconcileLedger(ctx)
	if err != nil {
		return nil, fmt.Errorf("reconcile ledger: %w", err)
	}
	issues := make([]LedgerIssue, len(rows))
	for i, row := range rows {
		issues[i] = LedgerIssue{Kind: row.Kind, ID: row.RecordID.String()}
	}
	return issues, nil
}

func (r *Reader) LedgerDataPresent(ctx context.Context, userID string) (bool, error) {
	id := platformdb.EntityID(userID)
	if !id.Valid {
		return false, application.ErrInvalidInput
	}
	present, err := r.queries.LedgerDataPresent(ctx, id)
	if err != nil {
		return false, fmt.Errorf("check ledger data: %w", err)
	}
	return present, nil
}
