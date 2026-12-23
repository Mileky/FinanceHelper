package debtdb

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/debts/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/finance/infrastructure/postgres"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

type Store struct{ q *dbgen.Queries }

var _ debts.Store = (*Store)(nil)

func New(tx pgx.Tx) *Store { return &Store{q: dbgen.New(tx)} }

func requiredID(s string) (pgtype.UUID, error) {
	id := platformdb.EntityID(s)
	if !id.Valid {
		return pgtype.UUID{}, daily.ErrInvalid
	}
	return id, nil
}

func key(owner, id string) (pgtype.UUID, pgtype.UUID, error) {
	user, err := requiredID(owner)
	if err != nil {
		return pgtype.UUID{}, pgtype.UUID{}, err
	}
	item, err := requiredID(id)
	return user, item, err
}

func date(s string) (pgtype.Date, error) {
	d, err := time.Parse(time.DateOnly, s)
	if err != nil || d.Year() < 1 || d.IsZero() {
		return pgtype.Date{}, daily.ErrInvalid
	}
	return pgtype.Date{Time: d, Valid: true}, nil
}

func dbError(err error) error {
	if errors.Is(err, pgx.ErrNoRows) {
		return daily.ErrNotFound
	}
	if e, ok := errors.AsType[*pgconn.PgError](err); ok {
		switch e.Code {
		case "23505":
			return daily.ErrConflict
		case "23514":
			if e.ConstraintName == "debt_payment_cap" {
				return daily.ErrConflict
			}
			return daily.ErrInvalid
		case "23503":
			return daily.ErrNotFound
		case "22003":
			return money.ErrRange
		case "22P02", "22007", "22008":
			return daily.ErrInvalid
		}
	}
	return err
}

func (s *Store) Create(ctx context.Context, owner string, d debts.Debt) error {
	user, id, err := key(owner, d.ID)
	if err != nil {
		return err
	}
	if d.Closed || d.Revision != 1 || len(d.Facts) != 0 || len(d.Versions) != 1 || d.Versions[0].Revision != 1 {
		return daily.ErrInvalid
	}
	opening, err := date(d.OpeningDate)
	if err != nil {
		return err
	}
	params := dbgen.CreateDebtParams{
		OwnerID: user, ID: id, Kind: d.Kind, Name: d.Name, Creditor: d.Creditor, Timezone: d.Timezone,
		OpeningDate: opening, OpeningBalance: postgres.MoneyToNumeric(d.OpeningBalance), OpeningSource: d.OpeningSource,
	}
	if d.CreditLimit != nil {
		params.CreditLimit = postgres.MoneyToNumeric(*d.CreditLimit)
	}
	if err := s.q.CreateDebt(ctx, params); err != nil {
		return dbError(err)
	}
	return s.appendTerms(ctx, user, id, d.Versions[0])
}

func (s *Store) appendTerms(ctx context.Context, user, id pgtype.UUID, v debts.Version) error {
	if v.Items == nil {
		v.Items = []debts.Item{}
	}
	snapshot, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return dbError(s.q.AppendTerms(ctx, dbgen.AppendTermsParams{OwnerID: user, DebtID: id, Snapshot: snapshot}))
}

func (s *Store) appendReversal(ctx context.Context, user, id pgtype.UUID, f debts.Fact) error {
	payment, transaction, err := key(f.ID, f.Reversal.ReversalTransactionID)
	if err != nil {
		return err
	}
	params := dbgen.AppendPaymentReversalParams{
		OwnerID: user, DebtID: id, PaymentID: payment, Revision: f.Reversal.Revision,
		ReversalTransactionID: transaction, Reason: f.Reversal.Reason,
		CreatedAt: pgtype.Timestamptz{Time: f.Reversal.CreatedAt, Valid: true},
	}
	if f.Reversal.ReplacementID != "" {
		params.ReplacementID, err = requiredID(f.Reversal.ReplacementID)
		if err != nil {
			return err
		}
	}
	return dbError(s.q.AppendPaymentReversal(ctx, params))
}

func (s *Store) Save(ctx context.Context, owner string, d debts.Debt) error {
	user, id, err := key(owner, d.ID)
	if err != nil {
		return err
	}
	hasFact := len(d.Facts) > 0 && d.Facts[len(d.Facts)-1].Revision == d.Revision
	hasTerms := len(d.Versions) > 0 && d.Versions[len(d.Versions)-1].Revision == d.Revision
	var reversed debts.Fact
	if n := len(d.ReversedPayments); n > 0 {
		reversed = d.ReversedPayments[n-1]
	}
	hasReversal := reversed.Reversal != nil && reversed.Reversal.Revision == d.Revision
	if d.Revision < 2 || d.Closed == (hasFact || hasTerms || hasReversal) || hasFact && hasReversal {
		return daily.ErrInvalid
	}
	n, err := s.q.AdvanceDebt(ctx, dbgen.AdvanceDebtParams{OwnerID: user, ID: id, PreviousRevision: d.Revision - 1, Closed: d.Closed})
	if err != nil {
		return dbError(err)
	}
	if n != 1 {
		return daily.ErrConflict
	}
	if hasReversal {
		if err := s.appendReversal(ctx, user, id, reversed); err != nil {
			return err
		}
	}
	if hasFact {
		details, err := json.Marshal(d.Facts[len(d.Facts)-1])
		if err != nil {
			return err
		}
		if err := s.q.AppendFact(ctx, dbgen.AppendFactParams{OwnerID: user, DebtID: id, Details: details}); err != nil {
			return dbError(err)
		}
	}
	if hasTerms {
		return s.appendTerms(ctx, user, id, d.Versions[len(d.Versions)-1])
	}
	return nil
}

func DataPresent(ctx context.Context, pool *pgxpool.Pool, owner string) (bool, error) {
	user, err := requiredID(owner)
	if err != nil {
		return false, err
	}
	return dbgen.New(pool).DebtDataPresent(ctx, user)
}
