package imports

import (
	"context"
	"slices"
	"strconv"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
)

type TransferReview struct {
	Action      string           `json:"action"`
	OptionCount int              `json:"option_count"`
	Options     []TransferOption `json:"options"`
}

type TransferOption struct {
	FromNumber int           `json:"from_number"`
	ToNumber   int           `json:"to_number,omitempty"`
	From       BalanceEffect `json:"from"`
	To         BalanceEffect `json:"to"`
	Amount     money.Money   `json:"amount"`
	Fee        money.Money   `json:"fee"`
	Before     money.Money   `json:"before"`
	Change     money.Money   `json:"change"`
	After      money.Money   `json:"after"`
}

func rowKey(r Row) string { return strconv.Itoa(r.Original.Number) }
func existingTransfer(r Row) bool {
	return slices.ContainsFunc(r.Candidates, func(v Candidate) bool { return v.Kind == daily.Transfer && v.ID != "" })
}
func transferRelated(r Row) bool {
	return r.Decision.CardID == "" && (r.Decision.Kind == daily.Transfer || existingTransfer(r) || slices.Contains(r.Warnings, "POSSIBLE_TRANSFER"))
}
func possible(r Row) bool {
	d := r.Decision
	return r.Status == Review && d.CardID == "" && d.AccountID != "" && d.PairNumber == 0 &&
		len(r.Original.Errors) == 0 && !existingTransfer(r) && slices.Contains(r.Warnings, "POSSIBLE_TRANSFER")
}
func opposite(r Row) movementKey {
	k := movementKey{r.Decision.Date, r.Original.Amount, daily.Income}
	if r.Original.Direction == daily.Income {
		k.direction = daily.Expense
	}
	return k
}

type optionsIndex struct {
	group map[movementKey][]*Row
	same  map[purchaseKey]int
}

func choices(rows []Row) optionsIndex {
	idx := optionsIndex{map[movementKey][]*Row{}, map[purchaseKey]int{}}
	for i := range rows {
		r := &rows[i]
		if !possible(*r) {
			continue
		}
		k := movementKey{r.Decision.Date, r.Original.Amount, r.Original.Direction}
		idx.group[k] = append(idx.group[k], r)
		idx.same[purchaseKey{k, r.Decision.AccountID}]++
	}
	return idx
}
func (idx optionsIndex) count(r Row) int {
	key := opposite(r)
	return len(idx.group[key]) - idx.same[purchaseKey{key, r.Decision.AccountID}]
}
func ambiguous(rows []Row) bool {
	idx := choices(rows)
	return slices.ContainsFunc(rows, func(r Row) bool { return possible(r) && idx.count(r) > 1 })
}

func (u session) transferRows(ctx context.Context, b Batch, number, after, limit int, status string) (daily.Page[Row], error) {
	rows, err := u.all(ctx, b)
	if err != nil {
		return daily.Page[Row]{}, err
	}
	i := slices.IndexFunc(rows, func(r Row) bool { return r.Original.Number == number })
	if i < 0 {
		return daily.Page[Row]{}, daily.ErrNotFound
	}
	items := []Row{}
	if source := rows[i]; possible(source) {
		for _, candidate := range choices(rows).group[opposite(source)] {
			if candidate.Decision.AccountID == source.Decision.AccountID || candidate.Original.Number <= after || status != "" && candidate.Status != status {
				continue
			}
			items = append(items, *candidate)
			if len(items) > limit {
				break
			}
		}
	}
	out := page(items, limit, rowKey)
	if err := u.describeTransfers(ctx, b, rows, out.Items, number); err != nil {
		return daily.Page[Row]{}, err
	}
	return out, nil
}

func (u session) describeTransfers(ctx context.Context, b Batch, all, rows []Row, focus int) error {
	index := choices(all)
	byNumber := make(map[int]*Row, len(all))
	for i := range all {
		byNumber[all[i].Original.Number] = &all[i]
	}
	cache := map[string]daily.Account{}
	get := func(id string) (daily.Account, error) {
		if a, ok := cache[id]; ok {
			return a, nil
		}
		a, err := u.Accounts.GetAccount(ctx, u.Owner, id)
		if err != nil {
			return a, err
		}
		cache[id] = a
		return a, nil
	}
	for i := range rows {
		row := &rows[i]
		if !transferRelated(*row) {
			continue
		}
		d := row.Decision
		review := &TransferReview{Options: []TransferOption{}}
		row.Transfer = review
		var counterparts []*Row
		switch {
		case row.Status == Skipped && row.FactID != "":
			review.Action = "DUPLICATE"
		case row.Status == Skipped:
			row.Transfer = nil
		case d.Kind == daily.Transfer && d.Action == Link && d.PairNumber == 0:
			review.Action = "LINKED"
		case d.Kind == daily.Transfer && d.TargetAccountID != "" && (d.Action == Create || d.Action == Link):
			review.Action = "SELECTED"
			review.OptionCount = 1
			counterparts = []*Row{byNumber[d.PairNumber]}
		case existingTransfer(*row) && row.Status == Review:
			review.Action = "LINK_EXISTING"
		case possible(*row) && index.count(*row) > 0:
			review.Action = "CONFIRM_PAIR"
			review.OptionCount = index.count(*row)
			if review.OptionCount > 1 {
				review.Action = "CHOOSE_PAIR"
			}
			for _, other := range index.group[opposite(*row)] {
				if other.Decision.AccountID == d.AccountID || focus != 0 && other.Original.Number != focus {
					continue
				}
				counterparts = append(counterparts, other)
				if len(counterparts) == 10 {
					break
				}
			}
		case row.Status != Review:
			row.Transfer = nil
		case row.Original.Direction == daily.Expense:
			review.Action = "SELECT_RECIPIENT"
		default:
			review.Action = "CHECK_SOURCE"
		}
		for _, candidate := range counterparts {
			from, to := row, candidate
			if row.Original.Direction == daily.Income {
				from, to = candidate, row
			}
			if from == nil {
				return daily.ErrConflict
			}
			target, number := from.Decision.TargetAccountID, 0
			if to != nil {
				target, number = to.Decision.AccountID, to.Original.Number
			}
			source, err := get(from.Decision.AccountID)
			if err != nil {
				return err
			}
			dest, err := get(target)
			if err != nil {
				return err
			}
			if b.Preview != nil && from.Status != Review && from.Status != Ready {
				for _, a := range b.Preview.Accounts {
					switch a.AccountID {
					case source.ID:
						source.Balance, source.Reserved = a.Before, a.Reserved
						source.OpeningDate = a.OpeningDate
					case dest.ID:
						dest.Balance, dest.Reserved = a.Before, a.Reserved
						dest.OpeningDate = a.OpeningDate
					}
				}
			}
			option, err := pairEffect(*from, number, source, dest)
			if err != nil {
				return err
			}
			review.Options = append(review.Options, option)
		}
	}
	return nil
}

func pairEffect(row Row, number int, source, dest daily.Account) (TransferOption, error) {
	row.Decision.Kind, row.Decision.TargetAccountID = daily.Transfer, dest.ID
	row.Decision.Action = Create
	row.Status = Ready
	c := calculation{flows: map[string]*accountFlow{}}
	c.include(row, map[string]string{source.ID: source.OpeningDate, dest.ID: dest.OpeningDate})
	c.balance(source, nil)
	c.balance(dest, nil)
	if c.err != nil {
		return TransferOption{}, c.err
	}
	return TransferOption{FromNumber: row.Original.Number, ToNumber: number, From: c.Accounts[0], To: c.Accounts[1],
		Amount: c.Transfers, Fee: c.TransferFees, Before: c.Before, Change: c.Change, After: c.After}, nil
}

type TransferPart struct {
	AccountID string       `json:"account_id"`
	TargetID  string       `json:"target_id"`
	Date      string       `json:"dt"`
	Amount    money.Money  `json:"amount"`
	Fee       *money.Money `json:"fee,omitempty"`
}

func verifyTransfers(ctx context.Context, store Store, b Batch, rows []Row) error {
	var parts []TransferPart
	type spent struct {
		account, date string
		amount        money.Money
	}
	fees := map[spent]bool{}
	for _, r := range rows {
		d := r.Decision
		if d.Action != Create || r.Status != Ready && r.Status != Queued || d.Kind != daily.Transfer {
			continue
		}
		net, err := r.net()
		if err != nil {
			return err
		}
		parts = append(parts, TransferPart{AccountID: d.AccountID, TargetID: d.TargetAccountID, Date: d.Date, Amount: net, Fee: d.TransferFee})
		if d.TransferFee != nil {
			fees[spent{d.AccountID, d.Date, *d.TransferFee}] = true
		}
	}
	if len(parts) == 0 {
		return nil
	}
	for _, r := range rows {
		d := r.Decision
		if (r.Status == Ready || r.Status == Queued) && d.Kind == daily.Expense && fees[spent{d.AccountID, d.Date, r.Original.Amount}] {
			return errSimilar
		}
	}
	conflict, err := store.TransferConflicts(ctx, b.OwnerID, b.ID, parts)
	if err != nil {
		return err
	}
	if conflict {
		return errSimilar
	}
	return nil
}
