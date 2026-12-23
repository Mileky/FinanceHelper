package importdb

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	"FinanceHelperBackend/internal/imports/application"
	"FinanceHelperBackend/internal/imports/infrastructure/postgres/internal/dbgen"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
)

func (s *Store) Rules(ctx context.Context, owner string) (map[string][]daily.Rule, error) {
	rows, err := s.q.Rules(ctx, platformdb.UUID(owner))
	if err != nil {
		return nil, err
	}
	out := map[string][]daily.Rule{}
	for _, r := range rows {
		out[r.Kind] = append(out[r.Kind], daily.Rule{ID: r.ID.String(), UserCategoryID: r.TargetUserCategoryID.String(),
			Merchant: r.Merchant, Description: r.Description, MCC: r.Mcc, Priority: r.Priority, Enabled: true})
	}
	return out, nil
}

type line struct {
	Num         int         `json:"num"`
	Account     string      `json:"account,omitempty"`
	Card        string      `json:"card,omitempty"`
	Date        string      `json:"dt,omitempty"`
	Amount      money.Money `json:"amount"`
	Direction   string      `json:"direction"`
	ExternalID  string      `json:"external_id,omitempty"`
	Merchant    string      `json:"merchant"`
	Description string      `json:"description"`
}

func (s *Store) Matches(ctx context.Context, b imports.Batch, rows []imports.Row) (map[int][]imports.Candidate, error) {
	lines := make([]line, len(rows))
	for i, r := range rows {
		x, d := r.Original, r.Decision
		account := d.AccountID
		if d.CardID != "" {
			account = ""
		}
		lines[i] = line{x.Number, account, d.CardID, d.Date, x.Amount, x.Direction, x.ExternalID, x.Merchant, x.Description}
	}
	raw, err := json.Marshal(lines)
	if err != nil {
		return nil, err
	}
	found, err := s.q.Matches(ctx, dbgen.MatchesParams{OwnerID: platformdb.UUID(b.OwnerID),
		BatchID: platformdb.UUID(b.ID), SourceHash: b.SourceHash, Sheet: b.Parameters.Options.Sheet, Lines: raw})
	if err != nil {
		return nil, err
	}
	result := map[int][]imports.Candidate{}
	for _, v := range found {
		result[int(v.LineNo)] = append(result[int(v.LineNo)], imports.Candidate{Kind: v.Kind, ID: v.FactID.String(), Revision: v.Revision})
	}
	return result, nil
}

func (s *Store) TransferConflicts(ctx context.Context, owner, batch string, parts []imports.TransferPart) (bool, error) {
	raw, err := json.Marshal(parts)
	if err != nil {
		return false, err
	}
	return s.q.TransferConflicts(ctx, dbgen.TransferConflictsParams{Parts: raw, OwnerID: platformdb.UUID(owner), BatchID: platformdb.UUID(batch)})
}

func (s *Store) ValidateLink(ctx context.Context, owner string, r imports.Row) error {
	d := r.Decision
	when, err := time.Parse(time.DateOnly, d.Date)
	if err != nil {
		return daily.ErrInvalid
	}
	date := pgtype.Date{Time: when, Valid: true}
	amount := financedb.MoneyToNumeric(r.Original.Amount)
	if d.CardID != "" || d.Kind == imports.DebtPayment {
		_, err = s.q.ExistingDebtFact(ctx, dbgen.ExistingDebtFactParams{OwnerID: platformdb.UUID(owner), Kind: d.Kind,
			AccountID: platformdb.UUID(d.AccountID), CardID: platformdb.UUID(d.CardID), ID: platformdb.UUID(d.FactID), Dt: date, Amount: amount})
		return dbError(err)
	}
	op, err := s.q.ExistingFact(ctx, dbgen.ExistingFactParams{OwnerID: platformdb.UUID(owner), ID: platformdb.UUID(d.FactID), Dt: date, Amount: amount})
	if errors.Is(err, pgx.ErrNoRows) && d.Kind == daily.Refund {
		_, err = s.q.ExistingDebtFact(ctx, dbgen.ExistingDebtFactParams{OwnerID: platformdb.UUID(owner), Kind: d.Kind,
			AccountID: platformdb.UUID(d.AccountID), ID: platformdb.UUID(d.FactID), Dt: date, Amount: amount})
		return dbError(err)
	}
	if err != nil {
		return dbError(err)
	}
	account := op.AccountID
	if op.Kind == daily.Transfer && r.Original.Direction == daily.Income {
		account = op.TargetAccountID
	}
	if op.Kind != d.Kind || account.String() != d.AccountID {
		return daily.ErrConflict
	}
	return nil
}

func (s *Store) Card(ctx context.Context, owner, id string) (imports.CardSource, error) {
	c, err := s.q.Card(ctx, dbgen.CardParams{OwnerID: platformdb.UUID(owner), ID: platformdb.UUID(id)})
	if err != nil {
		return imports.CardSource{}, dbError(err)
	}
	if c.Closed {
		return imports.CardSource{}, daily.ErrConflict
	}
	return imports.CardSource{Revision: c.Revision, OpeningDate: c.OpeningDate.Time.Format(time.DateOnly)}, nil
}

func (s *Store) CardPostingRevision(ctx context.Context, b imports.Batch, d imports.Decision) (int64, error) {
	rev, err := s.q.CardPostingRevision(ctx, dbgen.CardPostingRevisionParams{OwnerID: platformdb.UUID(b.OwnerID),
		BatchID: platformdb.UUID(b.ID), CardID: platformdb.UUID(d.CardID), InitialRevision: d.DebtRevision})
	if errors.Is(err, pgx.ErrNoRows) {
		return 0, daily.ErrConflict
	}
	return rev, err
}

func (s *Store) CardPurchaseID(ctx context.Context, b imports.Batch, d imports.Decision) (string, error) {
	id, err := s.q.CardPurchaseID(ctx, dbgen.CardPurchaseIDParams{OwnerID: platformdb.UUID(b.OwnerID),
		BatchID: platformdb.UUID(b.ID), CardID: platformdb.UUID(d.CardID), LineNo: int32(d.PurchaseNumber)})
	if err != nil {
		return "", dbError(err)
	}
	return id.String(), nil
}
