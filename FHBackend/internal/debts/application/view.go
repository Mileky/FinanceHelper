package debts

import (
	"context"
	"slices"
	"strings"
	"time"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func (d Debt) progress(v Version, today string) (Version, error) {
	paid := make(map[string]money.Money)
	links := d.statementLinks()
	for _, f := range d.Facts {
		id := f.InstallmentID
		if id == "" {
			id = links[f.ID]
		}
		if f.Kind != payment || id == "" {
			continue
		}
		regular, err := f.Amount.Sub(f.EarlyAmount)
		if err != nil {
			return Version{}, err
		}
		total, err := paid[id].Add(regular)
		if err != nil {
			return Version{}, err
		}
		paid[id] = total
	}
	v.Items = slices.Clone(v.Items)
	for i := range v.Items {
		row := &v.Items[i]
		if err := row.applyPayments(paid[row.ID], d.Kind == "CARD", today); err != nil {
			return Version{}, err
		}
	}
	return v, nil
}

func (row *Item) applyPayments(paid money.Money, card bool, today string) error {
	if card && paid.Compare(row.Amount) > 0 {
		paid = row.Amount
	}
	left, err := row.Amount.Sub(paid)
	if err != nil || left.Kopecks() < 0 {
		return daily.ErrConflict
	}
	row.Paid, row.Remaining = paid, left
	switch {
	case left.IsZero():
		row.Status = "PAID"
	case row.DueDate < today:
		row.Status = "OVERDUE"
	case paid.IsPositive():
		row.Status = "PARTIALLY_PAID"
	case row.DueDate == today:
		row.Status = "DUE"
	default:
		row.Status = "UPCOMING"
	}
	return nil
}

func (d Debt) balance(day string, book money.Money) (Balance, error) {
	b := Balance{AsOf: day, LedgerAccounted: book, Calculated: book}
	if d.OpeningSource == verified {
		b.BankConfirmed = &d.OpeningBalance
		b.ConfirmedAt = d.OpeningDate
	}
	var lastMovement string
	var lastRevision, confirmedRevision int64
	for _, f := range d.Facts {
		if f.BusinessDate > day || f.Kind == statement {
			continue
		}
		if f.BusinessDate >= lastMovement {
			lastMovement, lastRevision = f.BusinessDate, f.Revision
		}
		if f.Kind == reconciliation && f.BusinessDate >= b.ConfirmedAt {
			b.BankConfirmed = f.ConfirmedBalance
			b.ConfirmedAt = f.BusinessDate
			b.Drift = &f.Amount
			confirmedRevision = f.Revision
		}
	}
	if b.Drift != nil && lastRevision == confirmedRevision {
		var err error
		b.Calculated, err = book.Sub(*b.Drift)
		if err != nil {
			return Balance{}, err
		}
	}
	for _, v := range slices.Backward(d.Versions) {
		if v.EffectiveFrom > day {
			continue
		}
		for _, row := range v.Items {
			if row.DueDate <= day {
				b.Planned = row.Balance
			}
		}
		break
	}
	return b, nil
}

func describe(d Debt, at time.Time) (View, error) {
	today, err := localDate(d.Timezone, at)
	if err != nil {
		return View{}, err
	}
	schedule, err := d.progress(d.latest(), today)
	if err != nil {
		return View{}, err
	}
	balance, err := d.balance(today, d.LedgerBalance)
	if err != nil {
		return View{}, err
	}
	v := View{
		ID: d.ID, Kind: d.Kind, Name: d.Name, Creditor: d.Creditor, Timezone: d.Timezone,
		OpeningDate: d.OpeningDate, OpeningBalance: d.OpeningBalance, OpeningSource: d.OpeningSource,
		CreditLimit: d.CreditLimit, Revision: d.Revision, CreatedAt: d.Versions[0].CreatedAt,
		Schedule: schedule, Status: "ACTIVE", Balance: balance, Warnings: []string{},
	}
	if d.Closed {
		v.Status = "CLOSED"
	} else if d.Kind != "CARD" && d.LedgerBalance.IsZero() {
		v.Status = "PAID"
	}
	if len(d.Facts) > 0 {
		v.LastFact = &d.Facts[len(d.Facts)-1]
	}
	if balance.Drift != nil && !balance.Drift.IsZero() {
		v.Warnings = append(v.Warnings, "BALANCE_RECONCILED")
	}
	if d.CreditLimit != nil && d.LedgerBalance.Compare(*d.CreditLimit) > 0 {
		v.Warnings = append(v.Warnings, "CREDIT_LIMIT_EXCEEDED")
	}
	for _, f := range d.Facts {
		if f.Kind != payment {
			continue
		}
		if err := addTo(&v.InterestPaid, f.Split.Interest); err != nil {
			return View{}, err
		}
		if err := addTo(&v.FeesPaid, f.Split.Fees); err != nil {
			return View{}, err
		}
		if err := addTo(&v.PenaltiesPaid, f.Split.Penalties); err != nil {
			return View{}, err
		}
		if f.Source == estimated && !slices.Contains(v.Warnings, "ESTIMATED_ALLOCATION") {
			v.Warnings = append(v.Warnings, "ESTIMATED_ALLOCATION")
		}
	}
	for _, row := range schedule.Items {
		if row.Remaining.IsZero() || d.Closed {
			continue
		}
		if v.Next == nil || row.DueDate < v.Next.DueDate {
			v.Next = &row
		}
		if row.DueDate < today {
			if err := addTo(&v.Overdue, row.Remaining); err != nil {
				return View{}, err
			}
		}
		if left := d.remainingSplit(row); left != nil {
			for _, charge := range []money.Money{left.Interest, left.Fees, left.Penalties} {
				if err := addTo(&v.PlannedCharges, charge); err != nil {
					return View{}, err
				}
			}
		} else if !slices.Contains(v.Warnings, "UNKNOWN_ALLOCATION") {
			v.Warnings = append(v.Warnings, "UNKNOWN_ALLOCATION")
		}
	}
	if v.Next != nil && d.LedgerBalance.IsZero() {
		v.Status = "ACTIVE"
		v.Warnings = append(v.Warnings, "REVIEW_SCHEDULE_WITH_CREDITOR")
	}
	if v.Overdue.IsPositive() {
		v.Warnings = append(v.Warnings, "OVERDUE")
	}
	if d.Kind == "CARD" {
		v.Statement, v.GraceStatus = d.grace(today)
		if v.GraceStatus == "UNKNOWN" {
			v.Warnings = append(v.Warnings, "UNKNOWN_GRACE")
		}
	}
	return v, nil
}

func (s *Service) Get(ctx context.Context, p identity.Principal, id string) (View, error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (View, error) { return u.view(ctx, id) })
}
func (s *Service) Balance(ctx context.Context, p identity.Principal, id, asOf string) (Balance, error) {
	if !ledger.ValidDate(asOf) {
		return Balance{}, invalid("as_of", validation.InvalidDate)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (Balance, error) {
		d, err := u.read(ctx, id, true)
		if err != nil {
			return Balance{}, err
		}
		if asOf < d.OpeningDate {
			return Balance{}, daily.ErrBeforeOpening
		}
		book, err := u.store.Historical(ctx, u.Owner, id, asOf)
		if err != nil {
			return Balance{}, err
		}
		return d.balance(asOf, book)
	})
}

func (s *Service) Dashboard(ctx context.Context, p identity.Principal, month string) (Dashboard, error) {
	start, err := time.Parse("2006-01", month)
	if err != nil || start.Year() < 1 {
		return Dashboard{}, invalid("month", validation.InvalidMonth)
	}
	var result Dashboard
	_, err = s.work.WithinSnapshot(ctx, func(ctx context.Context, ports Ports) (struct{}, error) {
		u, err := daily.Authorize(ctx, ports.Finance, p)
		if err != nil {
			return struct{}{}, err
		}
		today, err := time.Parse(time.DateOnly, u.Today)
		if err != nil {
			return struct{}{}, daily.ErrInvalid
		}
		monthly, err := ports.Obligations(ctx, u.Owner, start, today)
		if err != nil {
			return struct{}{}, err
		}
		all, err := ports.Debts.List(ctx, u.Owner)
		if err != nil {
			return struct{}{}, err
		}
		result = Dashboard{Month: month, MonthlyObligations: monthly, PlannedChargesComplete: true}
		for _, d := range all {
			view, err := describe(d, u.At)
			if err != nil {
				return struct{}{}, err
			}
			if err := result.include(d, view); err != nil {
				return struct{}{}, err
			}
		}
		return struct{}{}, nil
	})
	if err != nil {
		return Dashboard{}, commandError(err)
	}
	return result, nil
}

func (r *Dashboard) include(d Debt, v View) error {
	if slices.Contains(v.Warnings, "UNKNOWN_ALLOCATION") {
		r.PlannedChargesComplete = false
	}
	for _, pair := range []struct {
		dst   *money.Money
		value money.Money
	}{
		{&r.TotalDebt, d.LedgerBalance}, {&r.Overdue, v.Overdue}, {&r.PlannedCharges, v.PlannedCharges},
	} {
		if err := addTo(pair.dst, pair.value); err != nil {
			return err
		}
	}
	for _, f := range d.Facts {
		if f.Kind != payment || !strings.HasPrefix(f.BusinessDate, r.Month) {
			continue
		}
		for _, pair := range []struct {
			dst   *money.Money
			value money.Money
		}{
			{&r.Payments, f.Amount}, {&r.Principal, f.Split.Principal}, {&r.Interest, f.Split.Interest}, {&r.Fees, f.Split.Fees}, {&r.Penalties, f.Split.Penalties},
		} {
			if err := addTo(pair.dst, pair.value); err != nil {
				return err
			}
		}
	}
	if v.Next != nil && (r.Next == nil || v.Next.DueDate < r.Next.DueDate) {
		r.Next, r.NextDebtID = v.Next, d.ID
	}
	return nil
}
