package dailydb

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	"FinanceHelperBackend/internal/finance/infrastructure/postgres/daily/internal/dbgen"
	"FinanceHelperBackend/internal/identity"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

type Store struct {
	q          *dbgen.Queries
	importHash string
}

func Bind(tx pgx.Tx) daily.Ports {
	s := &Store{q: dbgen.New(tx)}
	return daily.Ports{Commands: s, Accounts: s, Operations: s, Categories: s, Ledger: financedb.BindLedger(tx)}
}

func date(s string) pgtype.Date {
	t, err := time.Parse(time.DateOnly, s)
	return pgtype.Date{Time: t, Valid: err == nil}
}

func dbError(err error) error {
	if errors.Is(err, pgx.ErrNoRows) {
		return daily.ErrNotFound
	}
	if e, ok := errors.AsType[*pgconn.PgError](err); ok {
		switch e.Code {
		case "23514":
			if e.ConstraintName == "calendar_match_amount" || e.ConstraintName == "opening_revision" {
				return daily.ErrConflict
			}
		case "23505":
			return daily.ErrConflict
		case "22003":
			return money.ErrRange
		}
	}
	return err
}

func (s *Store) Authorize(ctx context.Context, p identity.Principal) (string, time.Time, error) {
	row, err := s.q.LockDailyActor(ctx, dbgen.LockDailyActorParams{OwnerID: platformdb.EntityID(p.UserID), SessionID: platformdb.EntityID(p.SessionID)})
	if errors.Is(err, pgx.ErrNoRows) {
		return "", time.Time{}, daily.ErrUnauthorized
	}
	return row.Timezone.String, row.At.Time, err
}

func (s *Store) Receipt(ctx context.Context, owner, scope, key string, hash [32]byte) ([]byte, error) {
	command := owner + ":" + scope + ":" + key
	digest := sha256.Sum256(append([]byte(command), hash[:]...))
	commandHash := hex.EncodeToString(digest[:])
	manualAction := scope
	if s.importHash != "" {
		manualAction = ""
		commandHash = s.importHash
	}
	if err := s.q.LockDailyKey(ctx, dbgen.LockDailyKeyParams{
		OwnerScopeKey: command, CommandHash: commandHash, ManualAction: manualAction,
		Confirmation: daily.AllocationConfirmation(ctx),
	}); err != nil {
		return nil, err
	}
	r, err := s.q.DailyReceipt(ctx, dbgen.DailyReceiptParams{OwnerID: platformdb.EntityID(owner), Scope: scope, IdempotencyKey: key})
	if errors.Is(err, pgx.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if !bytes.Equal(hash[:], r.RequestHash) {
		return nil, daily.ErrConflict
	}
	return r.Result, nil
}

func (s *Store) Complete(ctx context.Context, owner, id, scope string, meta daily.Metadata, hash [32]byte, result []byte) error {
	return dbError(s.q.CompleteDailyCommand(ctx, dbgen.CompleteDailyCommandParams{
		ID: platformdb.EntityID(id), OwnerID: platformdb.EntityID(owner), Scope: scope, IdempotencyKey: meta.Key,
		RequestHash: hash[:], CorrelationID: platformdb.EntityID(meta.RequestID), Result: result,
	}))
}

func (s *Store) Technical(ctx context.Context, owner, code string) (ledger.Account, error) {
	args := dbgen.LookupTechnicalParams{OwnerID: platformdb.EntityID(owner), Code: code}
	row, err := s.q.LookupTechnical(ctx, args)
	if errors.Is(err, pgx.ErrNoRows) {
		if err := s.q.LockTechnical(ctx, owner+":"+code); err != nil {
			return ledger.Account{}, err
		}
		row, err = s.q.LookupTechnical(ctx, args)
	}
	if err != nil {
		return ledger.Account{}, dbError(err)
	}
	return ledger.Account{ID: row.ID.String(), Code: code, Type: ledger.AccountType(row.AccountType)}, nil
}

func DataPresent(ctx context.Context, pool *pgxpool.Pool, owner string) (bool, error) {
	if !ledger.ValidID(owner) {
		return false, daily.ErrInvalid
	}
	found, err := dbgen.New(pool).DailyDataPresent(ctx, platformdb.EntityID(owner))
	if err != nil {
		return false, fmt.Errorf("check daily finance data: %w", err)
	}
	return found, nil
}
