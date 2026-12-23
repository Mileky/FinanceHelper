package dailydb

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"

	"github.com/jackc/pgx/v5"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/infrastructure/postgres"
	"FinanceHelperBackend/internal/finance/infrastructure/postgres/daily/internal/dbgen"
	"FinanceHelperBackend/internal/finance/internal/importauth"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

func BindImport(ctx context.Context, tx pgx.Tx, owner, jobID, groupKey string) (daily.Session, error) {
	if !ledger.ValidID(owner) || !ledger.ValidID(jobID) || groupKey == "" {
		return daily.Session{}, daily.ErrInvalid
	}
	q := dbgen.New(tx)
	row, err := q.LockApprovedImport(ctx, dbgen.LockApprovedImportParams{OwnerID: platformdb.EntityID(owner), BatchID: platformdb.EntityID(jobID)})
	if errors.Is(err, pgx.ErrNoRows) {
		return daily.Session{}, daily.ErrUnauthorized
	}
	if err != nil {
		return daily.Session{}, err
	}
	grant := importauth.Confirmed(owner, jobID)
	group := sha256.Sum256([]byte("import:" + owner + ":" + jobID + ":" + groupKey))
	s := &Store{q: q, importHash: hex.EncodeToString(group[:])}
	ports := daily.Ports{Commands: s, Accounts: s, Operations: s, Categories: s, Ledger: postgres.BindImportLedger(tx, grant)}
	return daily.ImportSession(ports, grant, owner, row.Timezone.String, row.At.Time)
}

func (s *Store) CurrentOpening(ctx context.Context, owner, ledgerAccountID string) (string, string, error) {
	row, err := s.q.CurrentOpening(ctx, dbgen.CurrentOpeningParams{OwnerID: platformdb.EntityID(owner), LedgerAccountID: platformdb.EntityID(ledgerAccountID)})
	if errors.Is(err, pgx.ErrNoRows) {
		return "", "", nil
	}
	if err != nil {
		return "", "", dbError(err)
	}
	return row.ID.String(), row.SourceID.String(), nil
}

func (s *Store) MoveOpening(ctx context.Context, owner, batchID, commandID string, prior daily.Account, proposed daily.RebaseInput, originalID string) error {
	if s.importHash == "" {
		return daily.ErrUnauthorized
	}
	return dbError(s.q.MoveOpening(ctx, dbgen.MoveOpeningParams{
		OwnerID: platformdb.EntityID(owner), BatchID: platformdb.EntityID(batchID), CommandID: platformdb.EntityID(commandID), AccountID: platformdb.EntityID(prior.ID),
		ExpectedRevision: proposed.ExpectedRevision, OldDate: date(prior.OpeningDate), OldBalance: postgres.MoneyToNumeric(prior.OpeningBalance),
		NewDate: date(proposed.NewDate), NewBalance: postgres.MoneyToNumeric(proposed.NewOpening), OriginalTransactionID: platformdb.EntityID(originalID),
	}))
}
