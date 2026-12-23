package daily

import (
	"context"
	"errors"
	"slices"
	"strings"

	"FinanceHelperBackend/internal/finance/application"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func (s *Service) CreateOperation(ctx context.Context, p identity.Principal, meta Metadata, in OperationInput) (Operation, error) {
	if in.Allocations != nil && len(in.Allocations) == 0 {
		return Operation{}, validation.Field(ErrInvalid, "allocations", validation.Required)
	}
	scope := "operation.create"
	if in.Kind == Transfer {
		scope = "transfer.create"
	}
	return mutate(ctx, s, p, meta, scope, in, func(ctx context.Context, u Session) (Operation, error) {
		return u.PostOperation(ctx, in)
	})
}

func (u Session) PostOperation(ctx context.Context, in OperationInput) (Operation, error) {
	return u.postOperation(ctx, in, "MANUAL")
}

func (u Session) postOperation(ctx context.Context, in OperationInput, source string) (Operation, error) {
	if !ledger.ValidID(u.CommandID) {
		return Operation{}, ErrInvalid
	}
	op := Operation{
		ID: newID(), Kind: in.Kind, AccountID: in.AccountID, TargetAccountID: in.TargetAccountID,
		BusinessDate: in.BusinessDate, Amount: in.Amount, Description: strings.TrimSpace(in.Description),
		Merchant: strings.TrimSpace(in.Merchant), MCC: in.MCC, Source: source, Revision: 1,
		Allocations: []Allocation{},
	}
	if err := u.validateOperation(op); err != nil {
		return Operation{}, err
	}
	switch op.Kind {
	case Transfer:
		if err := unexpectedClassification(in.Category != nil, in.Allocations != nil, in.Merchant != "", in.MCC != ""); err != nil {
			return Operation{}, err
		}
	case Income, Expense:
		parts, err := u.classify(ctx, op, in.Category, in.Allocations)
		if err != nil {
			return Operation{}, err
		}
		op.Allocations = parts
	default:
		return Operation{}, validation.Field(ErrInvalid, "kind", validation.Invalid)
	}
	return u.apply(ctx, nil, op, "CREATED")
}

func (u Session) validateOperation(op Operation) error {
	switch {
	case !ledger.ValidID(op.AccountID):
		return validation.Field(ErrInvalid, "account_id", validation.InvalidID)
	case !ledger.ValidDate(op.BusinessDate):
		return validation.Field(ErrInvalid, "business_date", validation.InvalidDate)
	case op.BusinessDate > u.Today:
		return validation.Field(ErrInvalid, "business_date", validation.OutOfRange)
	case !op.Amount.IsPositive():
		return validation.Field(ErrInvalid, "amount", validation.Positive)
	case op.Kind == Transfer && !ledger.ValidID(op.TargetAccountID):
		return validation.Field(ErrInvalid, "target_account_id", validation.InvalidID)
	case op.Kind == Transfer && op.TargetAccountID == op.AccountID:
		return validation.Field(ErrInvalid, "target_account_id", validation.Duplicate)
	case op.Kind != Transfer && op.TargetAccountID != "":
		return validation.Field(ErrInvalid, "target_account_id", validation.Unexpected)
	}
	return ValidateOperationText(op.Description, op.Merchant, op.MCC)
}

func unexpectedClassification(category, allocations, merchant, mcc bool) error {
	switch {
	case category:
		return validation.Field(ErrInvalid, "category", validation.Unexpected)
	case allocations:
		return validation.Field(ErrInvalid, "allocations", validation.Unexpected)
	case merchant:
		return validation.Field(ErrInvalid, "merchant", validation.Unexpected)
	case mcc:
		return validation.Field(ErrInvalid, "mcc", validation.Unexpected)
	}
	return nil
}

func ValidateOperationText(description, merchant, mcc string) error {
	switch {
	case !validText(description, 500):
		return validation.Field(ErrInvalid, "description", validation.Invalid)
	case !validText(merchant, 150):
		return validation.Field(ErrInvalid, "merchant", validation.Invalid)
	case !ValidMCC(mcc):
		return validation.Field(ErrInvalid, "mcc", validation.InvalidFormat)
	}
	return nil
}

func (u Session) ExpenseParts(ctx context.Context, total money.Money, parts []AllocationInput) ([]Allocation, error) {
	if len(parts) == 0 {
		return nil, validation.Field(ErrInvalid, "allocations", validation.Required)
	}
	return u.classify(ctx, Operation{Amount: total, Kind: Expense}, nil, parts)
}

func (u Session) classify(ctx context.Context, op Operation, ref *CategoryRef, parts []AllocationInput) ([]Allocation, error) {
	if parts != nil && (ref != nil || len(parts) == 0 || len(parts) > 100 || op.Kind != Expense) {
		return nil, validation.Field(ErrInvalid, "allocations", validation.Invalid)
	}
	if ref != nil && *ref == (CategoryRef{}) {
		return nil, validation.Field(ErrInvalid, "category", validation.Invalid)
	}
	implicit := parts == nil
	if implicit {
		one := AllocationInput{Amount: op.Amount}
		if ref != nil {
			one.Category = *ref
		}
		parts = []AllocationInput{one}
	}
	result := make([]Allocation, 0, len(parts))
	left := op.Amount
	for i, part := range parts {
		path := validation.Index("allocations", i)
		switch {
		case !part.Amount.IsPositive():
			return nil, validation.Field(ErrInvalid, path+".amount", validation.Positive)
		case part.Amount.Compare(left) > 0:
			return nil, validation.Field(ErrInvalid, path+".amount", validation.Mismatch)
		case !implicit && part.Category == (CategoryRef{}):
			return nil, validation.Field(ErrInvalid, path+".category", validation.Required)
		}
		left, _ = left.Sub(part.Amount)
		category, err := u.resolveCategory(ctx, op.Kind, part.Category, op.Merchant, op.Description, op.MCC)
		if errors.Is(err, ErrInvalid) {
			if implicit {
				return nil, validation.Field(err, "category", validation.Invalid)
			}
			return nil, validation.Field(err, path+".category", validation.Invalid)
		}
		if err != nil {
			return nil, err
		}
		necessity := category.DefaultNecessity
		if part.Necessity != nil {
			necessity = *part.Necessity
		}
		result = append(result, Allocation{ID: newID(), Category: category, Amount: part.Amount, Necessity: necessity})
	}
	if !left.IsZero() {
		return nil, validation.Field(ErrInvalid, "allocations", validation.Mismatch)
	}
	return result, nil
}

func affectedAccounts(before *Operation, op Operation) []string {
	ids := []string{op.AccountID}
	if op.TargetAccountID != "" {
		ids = append(ids, op.TargetAccountID)
	}
	if before != nil {
		for _, id := range []string{before.AccountID, before.TargetAccountID} {
			if id != "" && !slices.Contains(ids, id) {
				ids = append(ids, id)
			}
		}
	}
	return ids
}

func moneyChanged(before *Operation, op Operation) bool {
	return before == nil || op.Deleted || before.BusinessDate != op.BusinessDate || before.Amount != op.Amount ||
		before.AccountID != op.AccountID || before.TargetAccountID != op.TargetAccountID
}

func (u Session) apply(ctx context.Context, before *Operation, op Operation, action string) (Operation, error) {
	ids := affectedAccounts(before, op)
	accounts, err := u.Accounts.LockAccounts(ctx, u.Owner, ids)
	if err != nil {
		return Operation{}, err
	}
	if moneyChanged(before, op) {
		for _, a := range accounts {
			if a.Archived {
				return Operation{}, ErrArchived
			}
			if (a.ID == op.AccountID || a.ID == op.TargetAccountID) && op.BusinessDate < a.OpeningDate {
				return Operation{}, ErrBeforeOpening
			}
		}
		if err := u.post(ctx, before, &op, accounts); err != nil {
			return Operation{}, err
		}
	}
	if err := u.Operations.SaveOperation(ctx, u.Owner, u.CommandID, action, before, op); err != nil {
		return Operation{}, err
	}
	return u.withBalances(ctx, op, ids)
}

func (u Session) withBalances(ctx context.Context, op Operation, ids []string) (Operation, error) {
	for _, id := range ids {
		a, err := u.Accounts.GetAccount(ctx, u.Owner, id)
		if err != nil {
			return Operation{}, err
		}
		op.Balances = append(op.Balances, Balance{AccountID: id, Balance: a.Balance, Negative: a.Negative})
	}
	return op, nil
}

func (u Session) post(ctx context.Context, before *Operation, op *Operation, accounts map[string]Account) error {
	cmd := application.Command{Kind: application.Post, Meta: u.ledgerMeta("operation")}
	if before != nil {
		cmd.OriginalID = before.TransactionID
		cmd.Kind = application.Replace
	}
	if op.Deleted {
		cmd.Kind = application.Reverse
	} else {
		asset := accounts[op.AccountID].LedgerAccountID
		debit, credit := asset, ""
		switch op.Kind {
		case Transfer:
			debit, credit = accounts[op.TargetAccountID].LedgerAccountID, asset
		case Income, Expense, Refund:
			code := "expense:daily"
			if op.Kind == Income {
				code = "income:daily"
			}
			offset, err := u.technical(ctx, code)
			if err != nil {
				return err
			}
			credit = offset.ID
			if op.Kind == Expense {
				debit, credit = credit, debit
			}
		default:
			return ErrInvalid
		}
		cmd.Posting = ledger.Posting{SourceID: op.ID, SourceKind: "operation", BusinessDate: op.BusinessDate, Entries: []ledger.Entry{
			{AccountID: debit, Side: ledger.Debit, Amount: op.Amount},
			{AccountID: credit, Side: ledger.Credit, Amount: op.Amount},
		}}
	}
	result, err := u.Ledger.Apply(ctx, u.Actor, cmd)
	if err != nil {
		return err
	}
	if !op.Deleted {
		op.TransactionID = result.TransactionID
	}
	return nil
}

func (u Session) saveAdjustment(ctx context.Context, id string, a Account, delta money.Money, businessDate, reason string, receipt application.Result) error {
	op := Operation{ID: id, Kind: Adjustment, AccountID: a.ID, Amount: delta, BusinessDate: businessDate,
		Description: reason, Source: "MANUAL", Revision: 1, Allocations: []Allocation{}, TransactionID: receipt.TransactionID}
	return u.Operations.SaveOperation(ctx, u.Owner, u.CommandID, "RECONCILED", nil, op)
}
