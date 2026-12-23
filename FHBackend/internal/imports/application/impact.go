package imports

import (
	"context"
	"encoding/json"
	"maps"
	"slices"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/imports/domain/statement"
)

const feeCategory = "OTHER_REQUIRED"

type Impact struct {
	Token         string          `json:"token,omitempty"`
	Rows          int             `json:"rows"`
	IncomeCount   int             `json:"income_count"`
	ExpenseCount  int             `json:"expense_count"`
	TransferCount int             `json:"transfer_count"`
	TransferPairs int             `json:"transfer_pairs"`
	Duplicates    int             `json:"duplicates"`
	NeedsReview   int             `json:"needs_review"`
	Skipped       int             `json:"skipped"`
	Linked        int             `json:"linked"`
	Failed        int             `json:"failed"`
	Income        money.Money     `json:"income"`
	Expenses      money.Money     `json:"expenses"`
	Refunds       money.Money     `json:"refunds"`
	DebtPayments  money.Money     `json:"debt_payments"`
	Transfers     money.Money     `json:"transfers"`
	TransferFees  money.Money     `json:"transfer_fees"`
	CashFlow      money.Money     `json:"cash_flow"`
	Before        money.Money     `json:"before"`
	Change        money.Money     `json:"change"`
	OpeningChange money.Money     `json:"opening_change"`
	After         money.Money     `json:"after"`
	Accounts      []BalanceEffect `json:"accounts"`
	Warnings      []string        `json:"warnings"`
	BudgetExcess  []LimitEffect   `json:"budget_excess,omitempty"`
}

type BalanceEffect struct {
	AccountID     string      `json:"account_id"`
	OpeningDate   string      `json:"opening_date,omitempty"`
	Before        money.Money `json:"before"`
	OpeningChange money.Money `json:"opening_change"`
	Change        money.Money `json:"change"`
	After         money.Money `json:"after"`
	Reserved      money.Money `json:"reserved"`
	ReservedUsed  money.Money `json:"reserved_used"`
	Negative      bool        `json:"negative"`
}

type LimitEffect struct {
	Month    string                  `json:"month"`
	Category *daily.CategorySnapshot `json:"category,omitempty"`
	Limit    money.Money             `json:"limit"`
	Before   money.Money             `json:"before"`
	After    money.Money             `json:"after"`
	Excess   money.Money             `json:"excess"`
}

type ChangedPreview struct{ Preview *Impact }

func (*ChangedPreview) Error() string { return "import consequences changed" }

func (r Row) net() (money.Money, error) {
	if fee := r.Decision.TransferFee; fee != nil {
		return r.Original.Amount.Sub(*fee)
	}
	return r.Original.Amount, nil
}

func (v *Impact) warn(s string) {
	if !slices.Contains(v.Warnings, s) {
		v.Warnings = append(v.Warnings, s)
	}
}

type arithmetic struct{ err error }

func (c *arithmetic) add(a, b money.Money) money.Money {
	if c.err != nil {
		return money.Money{}
	}
	v, err := a.Add(b)
	c.err = err
	return v
}
func (c *arithmetic) sub(a, b money.Money) money.Money {
	if c.err != nil {
		return money.Money{}
	}
	v, err := a.Sub(b)
	c.err = err
	return v
}

type accountFlow struct {
	cash, posted, opening money.Money
	low, running          money.Money
}

type calculation struct {
	arithmetic
	Impact
	flows map[string]*accountFlow
}

func (c *calculation) account(id string) *accountFlow {
	if c.flows[id] == nil {
		c.flows[id] = &accountFlow{}
	}
	return c.flows[id]
}

func (c *calculation) movement(id string, amount money.Money, posted bool, early bool) {
	f := c.account(id)
	f.cash = c.add(f.cash, amount)
	if early {
		f.opening = c.sub(f.opening, amount)
	}
	if posted {
		f.posted = c.add(f.posted, amount)
	}
	if !early {
		f.running = c.add(f.running, amount)
		if f.running.Compare(f.low) < 0 {
			f.low = f.running
		}
	}
}

func (c *calculation) count(r Row) {
	switch r.Status {
	case Skipped:
		c.Skipped++
		if r.FactID != "" || slices.Contains(r.Warnings, "ALREADY_IMPORTED") {
			c.Duplicates++
			c.warn("DUPLICATES")
		}
	case Review:
		c.NeedsReview++
		if slices.Contains(r.Warnings, "POSSIBLE_DUPLICATE") || slices.Contains(r.Warnings, "DUPLICATE_EXTERNAL_ID") || slices.Contains(r.Warnings, "SIMILAR_ROW") {
			c.warn("POSSIBLE_DUPLICATES")
		}
		if slices.Contains(r.Warnings, "POSSIBLE_TRANSFER") || r.Decision.Kind == daily.Transfer {
			c.warn("UNRESOLVED_TRANSFERS")
		}
	case Failed:
		c.Failed++
	case Linked:
		c.Linked++
	case Ready, Queued:
		if r.Decision.Action == Link {
			c.Linked++
		}
	}
}

func (c *calculation) include(r Row, anchors map[string]string) {
	d, x := r.Decision, r.Original
	posted := r.Status == Created
	var zero money.Money
	if d.AccountID != "" {
		delta := x.Amount
		if x.Direction == daily.Expense || d.Kind == DebtPayment {
			delta = c.sub(zero, delta)
		}
		c.movement(d.AccountID, delta, posted, d.Date < anchors[d.AccountID])
	}
	switch d.Kind {
	case daily.Transfer:
		net, err := r.net()
		if err != nil {
			c.err = err
			return
		}
		c.TransferCount++
		if d.PairNumber != 0 {
			c.TransferPairs++
		}
		c.Transfers = c.add(c.Transfers, net)
		c.movement(d.TargetAccountID, net, posted, d.Date < anchors[d.TargetAccountID])
		if d.TransferFee != nil {
			c.ExpenseCount++
			c.Expenses = c.add(c.Expenses, *d.TransferFee)
			c.TransferFees = c.add(c.TransferFees, *d.TransferFee)
		}
	case daily.Income:
		c.IncomeCount++
		c.Income = c.add(c.Income, x.Amount)
	case daily.Expense, CardPurchase:
		c.ExpenseCount++
		c.Expenses = c.add(c.Expenses, x.Amount)
	case daily.Refund, CardRefund:
		c.Refunds = c.add(c.Refunds, x.Amount)
	case DebtPayment:
		c.DebtPayments = c.add(c.DebtPayments, x.Amount)
		if d.Split != nil {
			charges := c.sub(x.Amount, d.Split.Principal)
			if charges.IsPositive() {
				c.ExpenseCount++
				c.Expenses = c.add(c.Expenses, charges)
			}
		}
	}
}

func (c *calculation) summarize(rows []Row, b Batch, actual bool) {
	c.Impact = Impact{Rows: len(rows), Accounts: []BalanceEffect{}, Warnings: []string{}}
	c.flows = make(map[string]*accountFlow)
	anchors := map[string]string{}
	for _, r := range b.Rebases {
		anchors[r.AccountID] = r.OldDate
	}
	if b.Actual != nil {
		for _, a := range b.Actual.Accounts {
			f := c.account(a.AccountID)
			f.opening = a.OpeningChange
			f.posted = a.OpeningChange
		}
	}
	if actual && b.Preview != nil {
		for _, a := range b.Preview.Accounts {
			c.account(a.AccountID)
		}
	}
	type command struct {
		row   *Row
		group int
	}
	order := make([]command, 0, len(rows))
	for i := range rows {
		r := &rows[i]
		c.count(*r)
		if r.Decision.Action != Create || r.Status != Created && (actual || r.Status != Ready && r.Status != Queued) {
			continue
		}
		group := r.Original.Number
		d := r.Decision
		if d.Date < anchors[d.AccountID] || d.Date < anchors[d.TargetAccountID] {
			group = 0
		} else if d.PairNumber > 0 {
			group = min(group, d.PairNumber)
		}
		order = append(order, command{r, group})
	}
	slices.SortStableFunc(order, func(a, b command) int { return a.group - b.group })
	for _, step := range order {
		c.include(*step.row, anchors)
	}
}

func (c *calculation) balance(a daily.Account, approved *BalanceEffect) {
	f := c.flows[a.ID]
	var before, after money.Money
	if approved != nil {
		before, after = approved.Before, a.Balance
		a.OpeningDate = approved.OpeningDate
	} else {
		before = c.sub(a.Balance, f.posted)
		after = c.add(before, c.add(f.cash, f.opening))
	}
	change := c.sub(after, before)
	low := after
	if trough := c.add(before, f.low); trough.Compare(low) < 0 {
		low = trough
	}
	if low.Kopecks() < 0 {
		c.warn("NEGATIVE_BALANCE")
	}
	used := money.Money{}
	if approved != nil {
		if approved.Reserved.Compare(a.Reserved) > 0 {
			used = c.sub(approved.Reserved, a.Reserved)
		}
	} else if low.Compare(a.Reserved) < 0 && a.Reserved.IsPositive() {
		used = a.Reserved
		if low.IsPositive() {
			used = c.sub(a.Reserved, low)
		}
	}
	if used.IsPositive() {
		c.warn("RESERVED_FUNDS")
	}
	if !f.opening.IsZero() {
		c.warn("OPENING_CHANGED")
	}
	c.Accounts = append(c.Accounts, BalanceEffect{AccountID: a.ID, OpeningDate: a.OpeningDate, Before: before, After: after, Change: change,
		OpeningChange: f.opening, Reserved: a.Reserved, ReservedUsed: used, Negative: low.Kopecks() < 0})
	c.Before = c.add(c.Before, before)
	c.After = c.add(c.After, after)
	c.Change = c.add(c.Change, change)
	c.OpeningChange = c.add(c.OpeningChange, f.opening)
	c.CashFlow = c.add(c.CashFlow, f.cash)
}

func (u session) estimate(ctx context.Context, b Batch, rows []Row) (*Impact, error) {
	var c calculation
	c.summarize(rows, b, false)
	for _, id := range slices.Sorted(maps.Keys(c.flows)) {
		a, err := u.Accounts.GetAccount(ctx, u.Owner, id)
		if err != nil {
			return nil, err
		}
		c.balance(a, nil)
	}
	if len(b.Rebases) > 0 {
		c.warn("OPENING_CHANGED")
	}
	if ambiguous(rows) {
		c.warn("AMBIGUOUS_TRANSFER")
	}
	if err := u.limits(ctx, &c, rows); err != nil {
		return nil, err
	}
	if c.err != nil {
		return nil, c.err
	}
	raw, err := json.Marshal(struct {
		Batch   string
		Result  Impact
		Rebases []Rebase
	}{b.ID, c.Impact, b.Rebases})
	if err != nil {
		return nil, err
	}
	c.Token = digest(raw)
	return &c.Impact, nil
}

func (b *Batch) result(ctx context.Context, store Store, accounts daily.AccountStore) error {
	if b.Preview == nil {
		return nil
	}
	rows, err := store.Rows(ctx, b.OwnerID, b.ID, 0, statement.MaxRows, "")
	if err != nil {
		return err
	}
	var c calculation
	c.summarize(rows, *b, true)
	expected := make(map[string]BalanceEffect, len(b.Preview.Accounts))
	for _, x := range b.Preview.Accounts {
		expected[x.AccountID] = x
	}
	differences := []string{}
	for _, id := range slices.Sorted(maps.Keys(c.flows)) {
		a, err := accounts.GetAccount(ctx, b.OwnerID, id)
		if err != nil {
			return err
		}
		plan := expected[id]
		c.balance(a, &plan)
		if plan.After != a.Balance && !slices.Contains(differences, "BALANCES_CHANGED") {
			differences = append(differences, "BALANCES_CHANGED")
		}
	}
	if c.err != nil {
		return c.err
	}
	if c.Failed != b.Preview.Failed || c.NeedsReview != b.Preview.NeedsReview || c.Skipped != b.Preview.Skipped || c.Linked != b.Preview.Linked {
		differences = append(differences, "ROWS_CHANGED")
	}
	p := b.Preview
	if c.Income != p.Income || c.Expenses != p.Expenses || c.Refunds != p.Refunds || c.Transfers != p.Transfers ||
		c.CashFlow != p.CashFlow || c.DebtPayments != p.DebtPayments || c.OpeningChange != p.OpeningChange {
		differences = append(differences, "AMOUNTS_CHANGED")
	}
	b.Actual, b.Differences = &c.Impact, differences
	return nil
}
