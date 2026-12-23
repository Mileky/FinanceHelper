package postgres

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/finance/application"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/finance/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/finance/internal/importauth"
	"FinanceHelperBackend/internal/identity"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

func BindLedger(tx pgx.Tx) application.LedgerPoster {
	return application.NewPoster(&journal{q: dbgen.New(tx)})
}

type journal struct {
	q     *dbgen.Queries
	grant importauth.Grant
}

func BindImportLedger(tx pgx.Tx, grant importauth.Grant) application.LedgerPoster {
	return application.NewImportPoster(&journal{q: dbgen.New(tx), grant: grant}, grant)
}

func (j *journal) Reserve(ctx context.Context, actor identity.Principal, kind application.Kind, key string, hash [32]byte) (string, *application.Result, error) {
	owner := platformdb.EntityID(actor.UserID)
	if j.grant.Batch() != "" {
		if !j.grant.Allows(actor) {
			return "", nil, application.ErrUnauthorized
		}
	} else {
		_, err := j.q.LockLedgerActor(ctx, dbgen.LockLedgerActorParams{
			OwnerID: platformdb.EntityID(actor.UserID), SessionID: platformdb.EntityID(actor.SessionID),
		})
		if errors.Is(err, pgx.ErrNoRows) {
			return "", nil, application.ErrUnauthorized
		}
		if err != nil {
			return "", nil, fmt.Errorf("authorize ledger command: %w", err)
		}
	}

	id, err := j.q.ReserveLedgerCommand(ctx, dbgen.ReserveLedgerCommandParams{
		OwnerID: owner, CommandKind: string(kind), IdempotencyKey: key, RequestHash: hash[:],
	})
	if err == nil {
		return id.String(), nil, nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return "", nil, fmt.Errorf("reserve ledger command: %w", err)
	}
	row, err := j.q.ReadLedgerReceipt(ctx, dbgen.ReadLedgerReceiptParams{
		OwnerID: owner, CommandKind: string(kind), IdempotencyKey: key,
	})
	if err != nil {
		return "", nil, fmt.Errorf("read ledger receipt: %w", err)
	}
	if !bytes.Equal(row.RequestHash, hash[:]) {
		return "", nil, application.ErrConflict
	}
	return "", &application.Result{
		AccountID: row.AccountID.String(), TransactionID: row.TransactionID.String(),
		ReversalID: row.ReversalTransactionID.String(), PostedAt: row.PostedAt.Time.UTC(),
	}, nil
}

func (j *journal) Create(ctx context.Context, owner string, a ledger.Account) (application.Result, error) {
	at, err := j.q.CreateLedgerAccount(ctx, dbgen.CreateLedgerAccountParams{
		ID: platformdb.EntityID(a.ID), OwnerID: platformdb.EntityID(owner), Code: a.Code, AccountType: string(a.Type),
		NormalSide: string(a.Type.NormalSide()), Technical: a.Type.Technical(),
	})
	if err != nil {
		return application.Result{}, writeError("create ledger account", err)
	}
	return application.Result{AccountID: a.ID, PostedAt: at.Time.UTC()}, nil
}

func (j *journal) Original(ctx context.Context, owner, id string) (ledger.Posting, error) {
	uid, txID := platformdb.EntityID(owner), platformdb.EntityID(id)
	row, err := j.q.LockLedgerOriginal(ctx, dbgen.LockLedgerOriginalParams{OwnerID: uid, ID: txID})
	if errors.Is(err, pgx.ErrNoRows) {
		return ledger.Posting{}, application.ErrNotFound
	}
	if err != nil {
		return ledger.Posting{}, fmt.Errorf("lock original: %w", err)
	}
	reversed, err := j.q.WasReversed(ctx, dbgen.WasReversedParams{OwnerID: uid, ReversesTransactionID: txID})
	if err != nil {
		return ledger.Posting{}, fmt.Errorf("check ledger revision: %w", err)
	}
	if reversed || row.ReversesTransactionID.Valid {
		return ledger.Posting{}, application.ErrConflict
	}
	lines, err := j.q.ListOriginalEntries(ctx, dbgen.ListOriginalEntriesParams{OwnerID: uid, LedgerTransactionID: txID})
	if err != nil {
		return ledger.Posting{}, fmt.Errorf("read original entries: %w", err)
	}
	p := ledger.Posting{
		SourceKind: row.SourceKind, SourceID: row.SourceID.String(), BusinessDate: row.BusinessDate.Time.Format(time.DateOnly),
	}
	for _, line := range lines {
		amount, err := MoneyFromNumeric(line.Amount)
		if err != nil {
			return ledger.Posting{}, fmt.Errorf("decode original amount: %w", err)
		}
		p.Entries = append(p.Entries, ledger.Entry{AccountID: line.LedgerAccountID.String(), Side: ledger.Side(line.Side), Amount: amount})
	}
	return p, p.Validate()
}

func (j *journal) LockAccounts(ctx context.Context, owner string, ids []string) (map[string]ledger.Account, error) {
	params := dbgen.LockLedgerBalancesParams{OwnerID: platformdb.EntityID(owner)}
	for _, id := range ids {
		params.Ids = append(params.Ids, platformdb.EntityID(id))
	}
	rows, err := j.q.LockLedgerBalances(ctx, params)
	if err != nil {
		return nil, fmt.Errorf("lock balances: %w", err)
	}
	accounts := make(map[string]ledger.Account, len(rows))
	for _, row := range rows {
		id := row.ID.String()
		accounts[id] = ledger.Account{ID: id, Code: row.Code, Type: ledger.AccountType(row.AccountType)}
	}
	return accounts, nil
}

func (j *journal) Append(ctx context.Context, owner, originalID string, reversal, posting ledger.Posting) (application.Result, error) {
	at, err := j.q.LedgerPostingTime(ctx)
	if err != nil {
		return application.Result{}, fmt.Errorf("get ledger time: %w", err)
	}
	result := application.Result{PostedAt: at.Time.UTC()}
	lines := dbgen.InsertLedgerEntriesParams{OwnerID: platformdb.EntityID(owner)}
	for i, p := range []ledger.Posting{reversal, posting} {
		if len(p.Entries) == 0 {
			continue
		}
		date, err := time.Parse(time.DateOnly, p.BusinessDate)
		if err != nil {
			return application.Result{}, application.ErrInvalidInput
		}
		header := dbgen.InsertLedgerTransactionParams{
			OwnerID: lines.OwnerID, SourceKind: p.SourceKind, SourceID: platformdb.EntityID(p.SourceID),
			BusinessDate: pgtype.Date{Time: date, Valid: true}, PostedAt: at,
		}
		ref := &result.TransactionID
		if i == 0 {
			header.ReversesTransactionID = platformdb.EntityID(originalID)
			ref = &result.ReversalID
		} else {
			header.ReplacesTransactionID = platformdb.EntityID(originalID)
		}
		id, err := j.q.InsertLedgerTransaction(ctx, header)
		if err != nil {
			return application.Result{}, writeError("insert ledger transaction", err)
		}
		*ref = id.String()
		for _, line := range p.Entries {
			lines.TransactionIds = append(lines.TransactionIds, id)
			lines.AccountIds = append(lines.AccountIds, platformdb.EntityID(line.AccountID))
			lines.Sides = append(lines.Sides, string(line.Side))
			lines.Amounts = append(lines.Amounts, MoneyToNumeric(line.Amount))
		}
	}
	if err := j.q.InsertLedgerEntries(ctx, lines); err != nil {
		return application.Result{}, writeError("post ledger entries", err)
	}
	return result, nil
}

func (j *journal) Complete(ctx context.Context, owner, commandID string, cmd application.Command, result application.Result) error {
	audit := dbgen.InsertLedgerAuditParams{
		CommandID: platformdb.EntityID(commandID), OwnerID: platformdb.EntityID(owner), CommandKind: string(cmd.Kind),
		CorrelationID: platformdb.EntityID(cmd.Meta.RequestID), Reason: cmd.Meta.Reason,
		AccountID: platformdb.EntityID(result.AccountID), OriginalTransactionID: platformdb.EntityID(cmd.OriginalID),
		ReversalTransactionID: platformdb.EntityID(result.ReversalID), TransactionID: platformdb.EntityID(result.TransactionID),
		PostedAt: pgtype.Timestamptz{Time: result.PostedAt, Valid: true},
	}
	if err := j.q.InsertLedgerAudit(ctx, audit); err != nil {
		return fmt.Errorf("record ledger audit: %w", err)
	}
	if err := j.q.InsertLedgerEvent(ctx, dbgen.InsertLedgerEventParams{
		CommandID: audit.CommandID, OwnerID: audit.OwnerID, EventType: audit.CommandKind,
	}); err != nil {
		return fmt.Errorf("record local ledger event: %w", err)
	}
	return nil
}

func writeError(action string, err error) error {
	if e, ok := errors.AsType[*pgconn.PgError](err); ok {
		switch e.Code {
		case "23505":
			return application.ErrConflict
		case "22003":
			return money.ErrRange
		}
	}
	return fmt.Errorf("%s: %w", action, err)
}
