package imports

import (
	"context"
	"errors"
	"slices"
	"strings"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/imports/domain/statement"
	"FinanceHelperBackend/internal/platform/validation"
)

func countRows(rows []Row) Counts {
	c := Counts{Total: len(rows)}
	for _, r := range rows {
		switch r.Status {
		case Ready:
			c.Ready++
		case Review:
			c.NeedsReview++
		case Queued:
			c.Queued++
		case Created:
			c.Created++
		case Linked:
			c.Linked++
		case Failed:
			c.Failed++
		case Skipped:
			c.Skipped++
		}
	}
	return c
}

func terminal(status string) bool { return status == Created || status == Linked || status == Skipped }

func (u session) active(ctx context.Context, id string) (daily.Account, error) {
	if !ledger.ValidID(id) {
		return daily.Account{}, validation.Field(daily.ErrInvalid, "account_id", validation.InvalidID)
	}
	a, err := u.Accounts.GetAccount(ctx, u.Owner, id)
	if err == nil && a.Archived {
		return daily.Account{}, daily.ErrArchived
	}
	return a, err
}

func (u session) edit(ctx context.Context, r *Row, d Decision) error {
	if terminal(r.Status) {
		return daily.ErrConflict
	}
	old := r.Decision
	if d.CardID == "" && old.CardID != "" && (d.AccountID == "" || d.Kind == DebtPayment || d.Kind == "") {
		d.CardID = old.CardID
	}
	if d.AccountID == "" && d.CardID == "" && old.CardID == "" {
		d.AccountID = old.AccountID
	}
	if d.Date == "" {
		d.Date = old.Date
	}
	if d.Kind == "" {
		d.Kind = old.Kind
	}
	if d.TransferFee != nil {
		if d.Kind != daily.Transfer || d.Action != Create || d.CardID != "" || d.PairNumber <= 0 {
			return validation.Field(daily.ErrInvalid, "transfer_fee", validation.Unexpected)
		}
		if !d.TransferFee.IsPositive() || d.TransferFee.Compare(r.Original.Amount) >= 0 {
			return validation.Field(daily.ErrInvalid, "transfer_fee", validation.OutOfRange)
		}
	}
	if d.AllocationConfirmation != "" && (r.Reduction == nil || r.Reduction.Token != d.AllocationConfirmation) {
		return daily.ErrConflict
	}
	r.UserEdited = true
	r.Revision++
	r.Error, r.Reduction = "", nil
	switch d.Action {
	case Skip, Fix:
		r.Decision = Decision{Number: d.Number, Action: d.Action, Date: old.Date, AccountID: old.AccountID,
			CardID: old.CardID, Kind: old.Kind, Category: old.Category}
		r.Status = Review
		if d.Action == Skip {
			r.Status = Skipped
		}
		return nil
	case Create, Link:
	default:
		return validation.Field(daily.ErrInvalid, "action", validation.Invalid)
	}
	switch {
	case !ledger.ValidDate(d.Date):
		return validation.Field(daily.ErrInvalid, "date", validation.InvalidDate)
	case d.Date > u.Today:
		return validation.Field(daily.ErrInvalid, "date", validation.OutOfRange)
	case !r.Original.Amount.IsPositive():
		return validation.Field(daily.ErrInvalid, "number", validation.Invalid)
	}
	for _, code := range r.Original.Errors {
		if code != "INVALID_DATE" && code != "INVALID_ACCOUNT" {
			return validation.Field(daily.ErrInvalid, "number", validation.Invalid)
		}
	}
	if d.CardID == "" || d.AccountID != "" {
		if _, err := u.active(ctx, d.AccountID); err != nil {
			return err
		}
	}
	if d.Category == nil && d.Kind == old.Kind && d.Action == Create && (d.Kind == daily.Income || d.Kind == daily.Expense || d.Kind == CardPurchase) {
		d.Category = old.Category
	} else if d.Category != nil {
		r.CategorySource = "MANUAL"
	}
	r.Decision = d
	r.Status = Ready
	if d.CardID != "" {
		return u.validateCard(ctx, r)
	}
	return u.validate(ctx, *r)
}

func (u session) validate(ctx context.Context, r Row) error {
	d, x := r.Decision, r.Original
	if d.OccurrenceID != "" || d.OccurrenceRevision != 0 {
		switch {
		case !ledger.ValidID(d.OccurrenceID):
			return validation.Field(daily.ErrInvalid, "occurrence_id", validation.InvalidID)
		case d.OccurrenceRevision < 1:
			return validation.Field(daily.ErrInvalid, "occurrence_revision", validation.Positive)
		case d.Kind != daily.Expense && d.Kind != daily.Income:
			return validation.Field(daily.ErrInvalid, "kind", validation.Mismatch)
		}
	}
	if d.PurchaseNumber != 0 || d.Kind != daily.Transfer && (d.TargetAccountID != "" || d.PairNumber != 0) ||
		d.Kind != DebtPayment && (d.DebtID != "" || d.DebtRevision != 0 || d.InstallmentID != "" || d.Split != nil) ||
		d.Kind != daily.Refund && (d.PurchaseID != "" || d.RefundParts != nil) {
		return validation.Field(daily.ErrInvalid, "kind", validation.Mismatch)
	}
	switch d.Kind {
	case daily.Expense, daily.Income:
		if d.Kind != x.Direction {
			return validation.Field(daily.ErrInvalid, "kind", validation.Mismatch)
		}
	case daily.Refund:
		if x.Direction != daily.Income {
			return validation.Field(daily.ErrInvalid, "kind", validation.Mismatch)
		}
	case DebtPayment:
		if x.Direction != daily.Expense {
			return validation.Field(daily.ErrInvalid, "kind", validation.Mismatch)
		}
	case daily.Transfer:
	default:
		return validation.Field(daily.ErrInvalid, "kind", validation.Invalid)
	}
	if d.Action == Link {
		if !ledger.ValidID(d.FactID) || d.Category != nil || d.DebtID != "" || d.PurchaseID != "" || d.PairNumber != 0 ||
			d.TargetAccountID != "" || d.Split != nil || d.InstallmentID != "" || d.RefundParts != nil || d.DebtRevision != 0 {
			return validation.Field(daily.ErrInvalid, "fact_id", validation.Invalid)
		}
		return u.store.ValidateLink(ctx, u.Owner, r)
	}
	if d.FactID != "" || d.Action != Create {
		return validation.Field(daily.ErrInvalid, "fact_id", validation.Unexpected)
	}
	if d.Kind == daily.Income || d.Kind == daily.Expense {
		if d.Category == nil {
			return validation.Field(daily.ErrInvalid, "category", validation.Required)
		}
		_, err := u.Snapshot(ctx, d.Kind, *d.Category)
		if errors.Is(err, daily.ErrInvalid) {
			return validation.Field(err, "category", validation.Invalid)
		}
		return err
	}
	if d.Category != nil {
		return validation.Field(daily.ErrInvalid, "category", validation.Unexpected)
	}
	switch d.Kind {
	case daily.Transfer:
		if d.TargetAccountID == d.AccountID || x.Direction != daily.Expense || d.PairNumber < 0 {
			return validation.Field(daily.ErrInvalid, "target_account_id", validation.Mismatch)
		}
		_, err := u.active(ctx, d.TargetAccountID)
		if errors.Is(err, daily.ErrInvalid) {
			return validation.Field(err, "target_account_id", validation.InvalidID)
		}
		return err
	case daily.Refund:
		if !ledger.ValidID(d.PurchaseID) {
			return validation.Field(daily.ErrInvalid, "purchase_id", validation.InvalidID)
		}
	case DebtPayment:
		switch {
		case d.Split == nil:
			return validation.Field(daily.ErrInvalid, "split", validation.Required)
		case !d.Split.Valid(x.Amount):
			return validation.Field(daily.ErrInvalid, "split", validation.Mismatch)
		case !ledger.ValidID(d.DebtID):
			return validation.Field(daily.ErrInvalid, "debt_id", validation.InvalidID)
		case d.DebtRevision < 1:
			return validation.Field(daily.ErrInvalid, "debt_revision", validation.Positive)
		case d.InstallmentID != "" && !ledger.ValidID(d.InstallmentID):
			return validation.Field(daily.ErrInvalid, "installment_id", validation.InvalidID)
		}
	}
	return nil
}

func pair(rows map[int]*Row, d Decision) error {
	a, b := rows[d.Number], rows[d.PairNumber]
	direction, account := daily.Income, d.TargetAccountID
	if d.Kind == DebtPayment {
		direction, account = daily.Expense, d.AccountID
	}
	if a == nil || b == nil || a == b || terminal(b.Status) || b.Decision.CardID != "" || b.Decision.PairNumber != 0 || b.Original.Direction != direction ||
		len(b.Original.Errors) > 0 || b.Decision.Date != d.Date ||
		b.Decision.AccountID != account {
		return daily.ErrConflict
	}
	if d.TransferFee != nil {
		gross, err := b.Original.Amount.Add(*d.TransferFee)
		if err != nil || gross != a.Original.Amount {
			return validation.Field(daily.ErrInvalid, "transfer_fee", validation.Mismatch)
		}
	} else if b.Original.Amount != a.Original.Amount {
		return daily.ErrConflict
	}
	b.Decision = Decision{Number: d.PairNumber, Action: Link, Kind: d.Kind, AccountID: account,
		Date: d.Date, PairNumber: d.Number}
	if d.Kind == daily.Transfer {
		b.Decision.TargetAccountID = d.AccountID
	}
	b.Revision++
	b.Status, b.UserEdited, b.Error, b.Reduction = Ready, true, "", nil
	return nil
}

func (s *Service) Decide(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in Decisions) (Batch, error) {
	if err := validateRevision(id, in.ExpectedRevision); err != nil {
		return Batch{}, err
	}
	if len(in.Items) == 0 || len(in.Items) > statement.PreviewSize {
		return Batch{}, validation.Field(daily.ErrInvalid, "items", validation.OutOfRange)
	}
	return mutate(ctx, s, p, m, "decide", id, in, func(ctx context.Context, u session) (Batch, error) {
		b, err := u.store.Batch(ctx, u.Owner, id)
		if err != nil {
			return Batch{}, err
		}
		if b.Revision != in.ExpectedRevision || b.Status != Preview && b.Status != Partial {
			return Batch{}, daily.ErrConflict
		}
		rows, err := u.all(ctx, b)
		if err != nil {
			return Batch{}, err
		}
		byNo := map[int]*Row{}
		for i := range rows {
			byNo[rows[i].Original.Number] = &rows[i]
		}
		modified := map[int]bool{}
		for i, d := range in.Items {
			r := byNo[d.Number]
			path := validation.Index("items", i)
			switch {
			case r == nil:
				return Batch{}, validation.Field(daily.ErrInvalid, path+".number", validation.Invalid)
			case modified[d.Number]:
				return Batch{}, validation.Field(daily.ErrInvalid, path+".number", validation.Duplicate)
			case d.PairNumber != 0 && modified[d.PairNumber]:
				return Batch{}, validation.Field(daily.ErrInvalid, path+".pair_number", validation.Duplicate)
			}
			if paired := r.Decision.PairNumber; paired != 0 {
				other := byNo[paired]
				if other == nil || terminal(other.Status) {
					return Batch{}, daily.ErrConflict
				}
				other.Decision.PairNumber = 0
				other.Decision.TransferFee = nil
				other.Decision.TargetAccountID = ""
				other.Revision++
				other.flag("PAIR_RELEASED")
				if d.PairNumber != paired {
					modified[paired] = true
				}
			}
			if err := u.edit(ctx, r, d); err != nil {
				return Batch{}, validation.Prefix(err, path)
			}
			modified[d.Number] = true
			if r.Decision.PairNumber != 0 {
				if err := pair(byNo, r.Decision); err != nil {
					return Batch{}, validation.Prefix(err, path)
				}
				modified[r.Decision.PairNumber] = true
			}
		}
		if err := checkCardReferences(byNo); err != nil {
			return Batch{}, validation.Field(err, "items", validation.Mismatch)
		}
		if err := verifyTransfers(ctx, u.store, b, rows); err != nil {
			if errors.Is(err, errSimilar) {
				return Batch{}, daily.ErrConflict
			}
			return Batch{}, err
		}
		if err := u.computeRebases(ctx, &b, rows, Ready); err != nil {
			return Batch{}, err
		}
		b.Preview, err = u.estimate(ctx, b, rows)
		if err != nil {
			return Batch{}, err
		}
		changed := make([]Row, 0, len(modified))
		for _, r := range rows {
			if modified[r.Original.Number] {
				changed = append(changed, r)
			}
		}
		return u.save(ctx, b, changed)
	})
}

func (u session) computeRebases(ctx context.Context, b *Batch, rows []Row, status string) error {
	accounts := map[string]daily.Account{}
	changes := map[string]Rebase{}
	for _, r := range rows {
		d := r.Decision
		if r.Status != status || d.Action != Create {
			continue
		}
		for _, id := range []string{d.AccountID, d.TargetAccountID} {
			if id == "" {
				continue
			}
			a, ok := accounts[id]
			if !ok {
				var err error
				a, err = u.active(ctx, id)
				if err != nil {
					return err
				}
				accounts[id] = a
			}
			if d.Date >= a.OpeningDate {
				continue
			}
			v, ok := changes[id]
			if !ok {
				v = Rebase{AccountID: id, Revision: a.Revision, OldDate: a.OpeningDate, NewDate: d.Date,
					OldOpening: a.OpeningBalance, NewOpening: a.OpeningBalance}
			}
			v.NewDate = min(v.NewDate, d.Date)
			var err error
			if id == d.TargetAccountID || d.CardID == "" && r.Original.Direction == daily.Income {
				net, errNet := r.net()
				if errNet != nil {
					return errNet
				}
				v.NewOpening, err = v.NewOpening.Sub(net)
			} else {
				v.NewOpening, err = v.NewOpening.Add(r.Original.Amount)
			}
			if err != nil {
				return err
			}
			changes[id] = v
		}
	}
	b.Rebases = make([]Rebase, 0, len(changes))
	for _, v := range changes {
		b.Rebases = append(b.Rebases, v)
	}
	slices.SortFunc(b.Rebases, func(a, b Rebase) int { return strings.Compare(a.AccountID, b.AccountID) })
	return nil
}

func Group(b Batch, r Row) int {
	d := r.Decision
	if d.Action == Create || d.PairNumber != 0 {
		for _, a := range b.Rebases {
			if (a.AccountID == d.AccountID || a.AccountID == d.TargetAccountID) && d.Date < a.OldDate {
				return 0
			}
		}
	}
	if d.PairNumber > 0 {
		return min(d.Number, d.PairNumber)
	}
	return d.Number
}
