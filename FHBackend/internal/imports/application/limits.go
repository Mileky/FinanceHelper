package imports

import (
	"context"
	"errors"
	"maps"
	"slices"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/application/budgets"
)

func (u session) limits(ctx context.Context, c *calculation, rows []Row) error {
	months := map[string][]int{}
	byNumber := map[int]*Row{}
	for i := range rows {
		r := &rows[i]
		byNumber[r.Original.Number] = r
		d := r.Decision
		if (r.Status == Ready || r.Status == Queued) && d.Action == Create && d.Kind != daily.Income && (d.Kind != daily.Transfer || d.TransferFee != nil) {
			months[d.Date[:7]] = append(months[d.Date[:7]], i)
		}
	}
	cache := map[daily.CategoryRef]daily.CategorySnapshot{}
	for _, month := range slices.Sorted(maps.Keys(months)) {
		v, base, err := u.store.Budget(ctx, u.Owner, month)
		if err != nil {
			return err
		}
		if v == nil {
			continue
		}
		added := budgets.Actuals{System: map[string]money.Money{}, User: map[string]money.Money{}}
		add := func(category daily.CategorySnapshot, amount money.Money) {
			added.System[category.SystemCode] = c.add(added.System[category.SystemCode], amount)
			if id := category.UserCategoryID; id != "" {
				added.User[id] = c.add(added.User[id], amount)
			}
		}
		for _, i := range months[month] {
			r := &rows[i]
			d, amount := r.Decision, r.Original.Amount
			var category daily.CategoryRef
			switch d.Kind {
			case daily.Transfer:
				amount = *d.TransferFee
				category.SystemCode = feeCategory
			case DebtPayment:
				amount = c.sub(amount, d.Split.Principal)
				category.SystemCode = "MANDATORY_PAYMENTS"
			case daily.Refund, CardRefund:
				added.Total = c.sub(added.Total, amount)
				if len(v.Limits) == 0 {
					continue
				}
				if source := byNumber[d.PurchaseNumber]; source != nil && source.Decision.Category != nil {
					category = *source.Decision.Category
					amount = c.sub(money.Money{}, amount)
				} else {
					parts, err := u.refundCategories(ctx, *r, source)
					if err != nil {
						return err
					}
					if len(parts) == 0 {
						c.warn("CATEGORY_ESTIMATE_INCOMPLETE")
					}
					for _, part := range parts {
						add(part.Category, c.sub(money.Money{}, part.Amount))
					}
					continue
				}
			default:
				category = *d.Category
			}
			if d.Kind != daily.Refund && d.Kind != CardRefund {
				added.Total = c.add(added.Total, amount)
			}
			snapshot, found := cache[category]
			if !found {
				var err error
				snapshot, err = u.Snapshot(ctx, daily.Expense, category)
				if err != nil {
					return err
				}
				cache[category] = snapshot
			}
			add(snapshot, amount)
		}
		check := func(limit, before, change money.Money, category *daily.CategorySnapshot) {
			after := c.add(before, change)
			if change.IsPositive() && after.Compare(limit) > 0 {
				c.warn("BUDGET_EXCEEDED")
				c.BudgetExcess = append(c.BudgetExcess, LimitEffect{Month: month, Category: category,
					Limit: limit, Before: before, After: after, Excess: c.sub(after, limit)})
			}
		}
		check(v.TotalLimit, base.Total, added.Total, nil)
		for _, l := range v.Limits {
			cat := l.Category
			if id := cat.UserCategoryID; id != "" {
				check(l.Amount, base.User[id], added.User[id], &cat)
			} else {
				check(l.Amount, base.System[cat.SystemCode], added.System[cat.SystemCode], &cat)
			}
		}
	}
	return c.err
}

func (u session) refundCategories(ctx context.Context, row Row, source *Row) ([]daily.Allocation, error) {
	d := row.Decision
	var parts []daily.Allocation
	if d.CardID == "" {
		op, err := u.Operations.GetOperation(ctx, u.Owner, d.PurchaseID, false)
		if errors.Is(err, daily.ErrNotFound) {
			return nil, nil
		}
		if err != nil {
			return nil, err
		}
		parts = op.Allocations
	} else {
		id := d.PurchaseID
		if source != nil {
			id = source.FactID
			if id == "" {
				id = source.Decision.FactID
			}
		}
		card, err := u.debts.Read(ctx, u.Owner, d.CardID, false)
		if err != nil {
			return nil, err
		}
		for _, f := range card.Facts {
			if f.ID != id {
				continue
			}
			parts = f.Allocations
			if len(parts) == 0 && f.Category != nil {
				parts = []daily.Allocation{{ID: f.ID, Category: *f.Category, Amount: f.Amount}}
			}
			break
		}
	}
	out, err := daily.RefundAllocations(parts, nil, daily.RefundInput{Amount: row.Original.Amount, Allocations: d.RefundParts})
	if errors.Is(err, daily.ErrInvalid) || errors.Is(err, daily.ErrRefundLimit) {
		return nil, nil
	}
	return out, err
}
