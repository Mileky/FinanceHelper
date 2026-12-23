package daily

import (
	"context"
	"encoding/base64"
	"strings"
	"time"

	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

type AccountMovement struct {
	ID                    string      `json:"id"`
	AccountID             string      `json:"account_id"`
	LedgerTransactionID   string      `json:"ledger_transaction_id"`
	BusinessDate          string      `json:"business_date"`
	PostedAt              time.Time   `json:"posted_at"`
	Amount                money.Money `json:"amount"`
	Kind                  string      `json:"kind"`
	SourceKind            string      `json:"source_kind"`
	SourceID              string      `json:"source_id"`
	DebtID                string      `json:"debt_id,omitempty"`
	ReversesTransactionID string      `json:"reverses_transaction_id,omitempty"`
	ReplacesTransactionID string      `json:"replaces_transaction_id,omitempty"`
}

func (s *Service) AccountMovements(ctx context.Context, p identity.Principal, id string, f Filter) (Page[AccountMovement], error) {
	if _, err := f.PageSize(); err != nil {
		return Page[AccountMovement]{}, err
	}
	if !ledger.ValidID(id) {
		return Page[AccountMovement]{}, validation.Field(ErrInvalid, "id", validation.InvalidID)
	}
	if f.Cursor != "" && !ledger.ValidID(f.Cursor) {
		return Page[AccountMovement]{}, validation.Field(ErrInvalid, "cursor", validation.Invalid)
	}
	return within(ctx, s, p, func(ctx context.Context, u Session) (Page[AccountMovement], error) {
		account, err := u.Accounts.GetAccount(ctx, u.Owner, id)
		if err != nil {
			return Page[AccountMovement]{}, err
		}
		return u.Accounts.ListAccountMovements(ctx, u.Owner, account, f)
	})
}

func (s *Service) GetOperation(ctx context.Context, p identity.Principal, id string) (Operation, error) {
	if !ledger.ValidID(id) {
		return Operation{}, validation.Field(ErrInvalid, "id", validation.InvalidID)
	}
	return within(ctx, s, p, func(ctx context.Context, u Session) (Operation, error) {
		return u.Operations.Details(ctx, u.Owner, id)
	})
}

func (s *Service) Revisions(ctx context.Context, p identity.Principal, id string, f Filter) (Page[Revision], error) {
	if !ledger.ValidID(id) {
		return Page[Revision]{}, validation.Field(ErrInvalid, "id", validation.InvalidID)
	}
	return within(ctx, s, p, func(ctx context.Context, u Session) (Page[Revision], error) {
		if _, err := u.Operations.GetOperation(ctx, u.Owner, id, false); err != nil {
			return Page[Revision]{}, err
		}
		return u.Operations.Revisions(ctx, u.Owner, id, f)
	})
}

func (s *Service) ListOperations(ctx context.Context, p identity.Principal, f OperationFilter) (Page[Operation], error) {
	if err := f.validate(); err != nil {
		return Page[Operation]{}, err
	}
	return within(ctx, s, p, func(ctx context.Context, u Session) (Page[Operation], error) {
		return u.Operations.ListOperations(ctx, u.Owner, f)
	})
}

func (s *Service) Summary(ctx context.Context, p identity.Principal, f OperationFilter) (Totals, error) {
	if err := f.validate(); err != nil {
		return Totals{}, err
	}
	if f.Cursor != "" {
		return Totals{}, validation.Field(ErrInvalid, "cursor", validation.Unexpected)
	}
	return within(ctx, s, p, func(ctx context.Context, u Session) (Totals, error) {
		return u.Operations.Summary(ctx, u.Owner, f)
	})
}

func (f OperationFilter) validate() error {
	if _, err := f.PageSize(); err != nil {
		return err
	}
	switch f.Kind {
	case "", Expense, Income, Transfer, Refund, Adjustment:
	default:
		return validation.Field(ErrInvalid, "kind", validation.Invalid)
	}
	switch {
	case f.From != "" && !ledger.ValidDate(f.From):
		return validation.Field(ErrInvalid, "from", validation.InvalidDate)
	case f.To != "" && !ledger.ValidDate(f.To):
		return validation.Field(ErrInvalid, "to", validation.InvalidDate)
	case f.To != "" && f.To < f.From:
		return validation.Field(ErrInvalid, "to", validation.OutOfRange)
	case f.AccountID != "" && !ledger.ValidID(f.AccountID):
		return validation.Field(ErrInvalid, "account_id", validation.InvalidID)
	case f.UserCategoryID != "" && !ledger.ValidID(f.UserCategoryID):
		return validation.Field(ErrInvalid, "user_category_id", validation.InvalidID)
	case f.PurchaseID != "" && !ledger.ValidID(f.PurchaseID):
		return validation.Field(ErrInvalid, "purchase_id", validation.InvalidID)
	case f.SystemCode != "" && !categoryCode.MatchString(f.SystemCode):
		return validation.Field(ErrInvalid, "system_code", validation.Invalid)
	case !validText(f.Query, 200):
		return validation.Field(ErrInvalid, "q", validation.Invalid)
	}
	return nil
}

func Cursor(date time.Time, id string) string {
	return base64.RawURLEncoding.EncodeToString([]byte(date.Format(time.DateOnly) + "/" + id))
}

func ParseCursor(s string) (string, string, bool) {
	if len(s) != base64.RawURLEncoding.EncodedLen(47) {
		return "", "", false
	}
	raw, err := base64.RawURLEncoding.Strict().DecodeString(s)
	d, id, ok := strings.Cut(string(raw), "/")
	return d, id, err == nil && ok && ledger.ValidDate(d) && ledger.ValidID(id)
}
