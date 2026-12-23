package imports

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"

	"FinanceHelperBackend/internal/async"
	calendar "FinanceHelperBackend/internal/calendar/application"
	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
)

const groupsPerEvent = 25

func (s *Service) Process(ctx context.Context, e async.Event) error {
	if e.Validate() != nil || e.Queue() != async.Imports {
		return async.ErrPermanent
	}
	if e.Type == Enrich {
		return s.enrich(ctx, e)
	}
	for i := 0; i <= groupsPerEvent; i++ {
		var attempted []Row
		var finished bool
		var classify func(error) (string, *Reduction)
		_, err := s.work.WithinIdempotent(ctx, func(ctx context.Context, p Ports) (struct{}, error) {
			attempted, finished = nil, false
			classify = p.Failure
			b, ok, err := loadJob(ctx, p.Store, e)
			if err != nil || !ok {
				finished = true
				return struct{}{}, err
			}
			if b.Status != Processing || b.Revision != e.Data.Revision {
				finished = true
				return struct{}{}, p.Store.Remember(ctx, e)
			}
			rows, err := p.Store.NextGroup(ctx, b.OwnerID, b.ID)
			if err != nil {
				return struct{}{}, err
			}
			if len(rows) == 0 || i == groupsPerEvent {
				finished = true
				return struct{}{}, finish(ctx, p, b, e, len(rows) > 0)
			}
			attempted = slices.Clone(rows)
			return struct{}{}, apply(ctx, p, b, e, rows)
		})
		if err != nil {
			if len(attempted) == 0 {
				return err
			}
			code, reduction := classify(err)
			if code == "" {
				return err
			}
			if err = s.reject(ctx, e, attempted, code, reduction); err != nil {
				return err
			}
		}
		if finished {
			return nil
		}
	}
	return nil
}

func loadJob(ctx context.Context, store Store, e async.Event) (Batch, bool, error) {
	if err := store.LockOwner(ctx, e.OwnerID); err != nil {
		return Batch{}, false, err
	}
	ok, err := store.Processable(ctx, e)
	if err != nil || !ok {
		return Batch{}, false, err
	}
	b, err := store.Batch(ctx, e.OwnerID, e.AggregateID)
	return b, err == nil, err
}

func finish(ctx context.Context, p Ports, b Batch, e async.Event, more bool) error {
	store := p.Store
	if more {
		if err := store.Enqueue(ctx, b, Confirmed, e.CorrelationID); err != nil {
			return err
		}
	} else {
		counts, err := store.Counts(ctx, b.OwnerID, b.ID)
		if err != nil {
			return err
		}
		if counts.Queued != 0 {
			return daily.ErrConflict
		}
		b.Counts, b.Status = counts, Completed
		if counts.NeedsReview+counts.Failed+counts.Ready > 0 {
			b.Status = Partial
		}
		if err := b.result(ctx, store, p.Finance.Accounts); err != nil {
			return err
		}
		if err := b.refreshRebases(ctx, p.Finance.Accounts); err != nil {
			return err
		}
		b.Revision++
		if err := store.SaveBatch(ctx, b); err != nil {
			return err
		}
	}
	return store.Remember(ctx, e)
}

func (b *Batch) refreshRebases(ctx context.Context, accounts daily.AccountStore) error {
	if len(b.Rebases) == 0 {
		return nil
	}
	if b.Counts.Failed+b.Counts.Ready == 0 {
		b.Rebases = []Rebase{}
		return nil
	}
	ids := make([]string, len(b.Rebases))
	for i, r := range b.Rebases {
		ids[i] = r.AccountID
	}
	current, err := accounts.LockAccounts(ctx, b.OwnerID, ids)
	if err != nil {
		return err
	}
	for i, r := range b.Rebases {
		a := current[r.AccountID]
		if a.Archived || a.OpeningDate != r.OldDate || a.OpeningBalance != r.OldOpening {
			b.Rebases = []Rebase{}
			return nil
		}
		b.Rebases[i].Revision = a.Revision
	}
	return nil
}

func (s *Service) reject(ctx context.Context, e async.Event, before []Row, code string, reduction *Reduction) error {
	_, err := s.work.WithinIdempotent(ctx, func(ctx context.Context, p Ports) (struct{}, error) {
		b, ok, err := loadJob(ctx, p.Store, e)
		if err != nil || !ok || b.Status != Processing || b.Revision != e.Data.Revision {
			return struct{}{}, err
		}
		rows, err := p.Store.NextGroup(ctx, b.OwnerID, b.ID)
		if err != nil || len(rows) != len(before) {
			return struct{}{}, err
		}
		var updated map[int][]Candidate
		if code == "POSSIBLE_DUPLICATE" || code == "DUPLICATE_REFERENCE" {
			updated, err = p.Store.Matches(ctx, b, rows)
			if err != nil {
				return struct{}{}, err
			}
		}
		for i := range rows {
			r := &rows[i]
			if r.Original.Number != before[i].Original.Number || r.Revision != before[i].Revision {
				return struct{}{}, nil
			}
			r.Error, r.Reduction, r.Status = code, reduction, Failed
			if reduction != nil || code == "DUPLICATE_REFERENCE" || code == "POSSIBLE_DUPLICATE" {
				r.Status = Review
			}
			if updated != nil {
				r.Candidates = append([]Candidate{}, updated[r.Original.Number]...)
			}
			r.Decision.AllocationConfirmation = ""
		}
		return struct{}{}, p.Store.SaveRows(ctx, b, rows)
	})
	return err
}

func Failure(err error) string {
	for _, v := range []struct {
		err  error
		code string
	}{
		{errDuplicate, "DUPLICATE_REFERENCE"}, {errSimilar, "POSSIBLE_DUPLICATE"},
		{daily.ErrBeforeOpening, "BEFORE_OPENING"}, {daily.ErrArchived, "ARCHIVED"},
		{daily.ErrRefundLimit, "REFUND_LIMIT"}, {daily.ErrInvalid, "INVALID_DECISION"},
		{daily.ErrConflict, "CONFLICT"}, {daily.ErrNotFound, "NOT_FOUND"}, {money.ErrRange, "MONEY_RANGE"},
	} {
		if errors.Is(err, v.err) {
			return v.code
		}
	}
	return ""
}

var (
	errDuplicate = errors.New("statement reference already exists")
	errSimilar   = errors.New("new potential duplicate since preview")
)

func verify(ctx context.Context, store Store, b Batch, rows []Row) error {
	if err := verifyTransfers(ctx, store, b, rows); err != nil {
		return err
	}
	matches, err := store.Matches(ctx, b, rows)
	if err != nil {
		return err
	}
	for _, r := range rows {
		for _, c := range matches[r.Original.Number] {
			switch c.Kind {
			case "EXACT", "EXTERNAL_ID":
				return errDuplicate
			case "SIMILAR", "OPERATION", DebtPayment, CardPurchase, CardRefund, daily.Refund, "TRANSFER", "OCCURRENCE", "INSTALLMENT", "PURCHASE":
				if r.Decision.Action == Create && !slices.Contains(r.Candidates, c) {
					return errSimilar
				}
			case "BATCH_FACT":
				confirmedSimilar := r.UserEdited && slices.Contains(r.Warnings, "SIMILAR_ROW")
				if r.Decision.Action == Create && !confirmedSimilar && !slices.Contains(r.Candidates, c) {
					return errSimilar
				}
			}
		}
	}
	return nil
}

func groupKey(rows []Row, b Batch) (string, string, error) {
	decisions := make([]Decision, len(rows))
	token := ""
	for i, r := range rows {
		d := r.Decision
		if d.AllocationConfirmation != "" {
			token = d.AllocationConfirmation
		}
		d.AllocationConfirmation = ""
		decisions[i] = d
	}
	var rebases []Rebase
	if Group(b, rows[0]) == 0 {
		rebases = b.Rebases
	}
	raw, err := json.Marshal(struct {
		Decisions []Decision
		Rebases   []Rebase
	}{decisions, rebases})
	return digest(raw), token, err
}

func apply(ctx context.Context, p Ports, b Batch, e async.Event, rows []Row) error {
	if err := verify(ctx, p.Store, b, rows); err != nil {
		return err
	}
	key, token, err := groupKey(rows, b)
	if err != nil {
		return err
	}
	if token != "" {
		ctx = daily.WithAllocationConfirmation(ctx, token)
	}
	u, err := p.BindImport(ctx, b.OwnerID, b.ID, key)
	if err != nil {
		return err
	}
	if Group(b, rows[0]) == 0 {
		for _, a := range b.Rebases {
			meta := daily.Metadata{Key: key + "." + a.AccountID, RequestID: e.CorrelationID}
			_, err := u.Rebase(ctx, meta, daily.RebaseInput{AccountID: a.AccountID, ExpectedRevision: a.Revision,
				NewDate: a.NewDate, NewOpening: a.NewOpening})
			if err != nil {
				return err
			}
		}
	}
	pairs := make(map[int]string)
	for i := range rows {
		r := &rows[i]
		d := r.Decision
		if d.Action == Link && d.PairNumber != 0 {
			continue
		}
		meta := daily.Metadata{Key: fmt.Sprintf("%d.%d", d.Number, r.Revision), RequestID: e.CorrelationID}
		id, err := post(ctx, p, u, meta, b, *r)
		if err != nil {
			return err
		}
		if d.TransferFee != nil {
			fee, err := u.ImportOperation(ctx, daily.Metadata{Key: meta.Key + ".fee", RequestID: e.CorrelationID}, daily.OperationInput{
				Kind: daily.Expense, AccountID: d.AccountID, BusinessDate: d.Date, Amount: *d.TransferFee,
				Category: &daily.CategoryRef{SystemCode: feeCategory}, Description: "Комиссия за перевод",
			})
			if err != nil {
				return err
			}
			r.FeeFactID = fee.ID
		}
		r.FactID, r.Status = id, Created
		if d.Action == Link {
			r.Status = Linked
		}
		if d.PairNumber != 0 {
			pairs[d.PairNumber] = id
		}
	}
	for i := range rows {
		r := &rows[i]
		if id := pairs[r.Original.Number]; id != "" {
			r.FactID, r.Status = id, Linked
		}
		if r.FactID == "" {
			return daily.ErrConflict
		}
		r.Decision.AllocationConfirmation = ""
		if err := p.Store.RecordFact(ctx, b, *r); err != nil {
			if errors.Is(err, daily.ErrConflict) {
				return errDuplicate
			}
			return err
		}
	}
	return p.Store.SaveRows(ctx, b, rows)
}

func post(ctx context.Context, p Ports, u daily.Session, m daily.Metadata, b Batch, r Row) (string, error) {
	d, x := r.Decision, r.Original
	var id string
	switch {
	case d.Action == Link:
		if err := p.Store.ValidateLink(ctx, u.Owner, r); err != nil {
			return "", err
		}
		id = d.FactID
	case d.CardID != "":
		return postCard(ctx, p, u, m, b, r)
	case d.Kind == DebtPayment:
		view, err := debts.ImportPayment(ctx, u, p.Debts, m, d.DebtID, debts.PaymentInput{
			ExpectedRevision: d.DebtRevision, BusinessDate: d.Date, AccountID: d.AccountID,
			Amount: x.Amount, InstallmentID: d.InstallmentID, Split: d.Split, Source: "USER",
		})
		if err != nil {
			return "", err
		}
		if view.LastFact == nil {
			return "", daily.ErrConflict
		}
		id = view.LastFact.ID
	case d.Kind == daily.Refund:
		op, err := u.ImportRefund(ctx, m, d.PurchaseID, daily.RefundInput{AccountID: d.AccountID, BusinessDate: d.Date,
			Amount: x.Amount, Description: x.Description, Allocations: d.RefundParts})
		if err != nil {
			return "", err
		}
		id = op.ID
	default:
		if d.Kind == daily.Transfer {
			x.Merchant = ""
			x.MCC = ""
		}
		amount, err := r.net()
		if err != nil {
			return "", err
		}
		op, err := u.ImportOperation(ctx, m, daily.OperationInput{Kind: d.Kind, AccountID: d.AccountID,
			TargetAccountID: d.TargetAccountID, Amount: amount, BusinessDate: d.Date, Description: x.Description,
			Merchant: x.Merchant, MCC: x.MCC, Category: d.Category})
		if err != nil {
			return "", err
		}
		id = op.ID
	}
	if d.OccurrenceID != "" {
		_, err := calendar.ImportMatch(ctx, u, p.Calendar, m, d.OccurrenceID, calendar.MatchInput{
			ExpectedRevision: d.OccurrenceRevision, OperationID: id})
		if err != nil {
			return "", err
		}
	}
	return id, nil
}
