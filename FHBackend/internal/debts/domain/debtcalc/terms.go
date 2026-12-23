package debtcalc

import (
	"slices"
	"strings"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/platform/validation"
)

func validDate(s string) bool {
	d, err := time.Parse(time.DateOnly, s)
	return err == nil && d.Year() > 0
}

func monthDate(anchor time.Time, delta int) time.Time {
	last := time.Date(anchor.Year(), anchor.Month()+time.Month(delta)+1, 0, 0, 0, 0, 0, time.UTC)
	return last.AddDate(0, 0, min(0, anchor.Day()-last.Day()))
}

func (t Terms) Calculated() bool { return t.Method == Annuity || t.Method == Differentiated }

func (t Terms) Validate(kind, asOf string) error {
	if !validDate(asOf) {
		return validation.Field(ErrInvalid, "effective_from", validation.InvalidDate)
	}
	switch kind {
	case "CARD":
		if t.Calculated() {
			return validation.Field(ErrInvalid, "terms.method", validation.Invalid)
		}
	case "CONSUMER", "AUTO", "MORTGAGE":
		if t.Calculated() && t.AnnualRate == nil {
			return validation.Field(ErrInvalid, "terms.annual_rate", validation.Required)
		}
	case "INSTALLMENT", "PERSONAL", "OTHER":
	default:
		return validation.Field(ErrInvalid, "kind", validation.Invalid)
	}
	if err := t.validateRates(); err != nil {
		return validation.Prefix(err, "terms")
	}
	_, err := t.dates(asOf)
	return validation.Prefix(err, "terms")
}

func (t Terms) validateRates() error {
	switch {
	case !t.Calculated() && t.Method != Manual && t.Method != "":
		return validation.Field(ErrInvalid, "method", validation.Invalid)
	case !slices.Contains([]string{"", "ACT/365", "ACT/366", "30/360"}, t.DayCount):
		return validation.Field(ErrInvalid, "day_count", validation.Invalid)
	case !slices.Contains([]string{"", "HALF_UP", "HALF_EVEN"}, t.Rounding):
		return validation.Field(ErrInvalid, "rounding", validation.Invalid)
	case !slices.Contains([]string{"", "PERIOD", "DAILY"}, t.Timing):
		return validation.Field(ErrInvalid, "timing", validation.Invalid)
	case t.MinimumPayment != nil && t.MinimumPayment.Kopecks() < 0:
		return validation.Field(ErrInvalid, "minimum_payment", validation.NonNegative)
	case t.AnnualRate != nil && strings.HasPrefix(t.AnnualRate.String(), "-"):
		return validation.Field(ErrInvalid, "annual_rate", validation.NonNegative)
	case len(t.RateChanges) > MaxPeriods:
		return validation.Field(ErrInvalid, "rate_changes", validation.OutOfRange)
	}
	var prev string
	for i, c := range t.RateChanges {
		switch {
		case !validDate(c.EffectiveFrom):
			return validation.Field(ErrInvalid, validation.Index("rate_changes", i)+".effective_from", validation.InvalidDate)
		case c.EffectiveFrom <= prev:
			return validation.Field(ErrInvalid, validation.Index("rate_changes", i)+".effective_from", validation.OutOfRange)
		case strings.HasPrefix(c.AnnualRate.String(), "-"):
			return validation.Field(ErrInvalid, validation.Index("rate_changes", i)+".annual_rate", validation.NonNegative)
		}
		prev = c.EffectiveFrom
	}
	return nil
}

func (t Terms) dates(asOf string) ([]string, error) {
	if len(t.DueDates) > 0 {
		switch {
		case t.Periods != 0:
			return nil, validation.Field(ErrInvalid, "periods", validation.Unexpected)
		case t.FirstDueDate != "":
			return nil, validation.Field(ErrInvalid, "first_due_date", validation.Unexpected)
		case len(t.DueDates) > MaxPeriods:
			return nil, validation.Field(ErrInvalid, "due_dates", validation.OutOfRange)
		}
		prev := asOf
		for i, date := range t.DueDates {
			if !validDate(date) {
				return nil, validation.Field(ErrInvalid, validation.Index("due_dates", i), validation.InvalidDate)
			}
			if date <= prev {
				return nil, validation.Field(ErrInvalid, validation.Index("due_dates", i), validation.OutOfRange)
			}
			prev = date
		}
		return t.DueDates, nil
	}
	if !t.Calculated() && t.Periods == 0 && t.FirstDueDate == "" {
		return nil, nil
	}
	switch {
	case t.Periods < 1 || t.Periods > MaxPeriods:
		return nil, validation.Field(ErrInvalid, "periods", validation.OutOfRange)
	case !validDate(t.FirstDueDate):
		return nil, validation.Field(ErrInvalid, "first_due_date", validation.InvalidDate)
	case t.FirstDueDate <= asOf:
		return nil, validation.Field(ErrInvalid, "first_due_date", validation.OutOfRange)
	}
	first, _ := time.Parse(time.DateOnly, t.FirstDueDate)
	if monthDate(first, t.Periods-1).Year() > 9999 {
		return nil, validation.Field(ErrInvalid, "periods", validation.OutOfRange)
	}
	dates := make([]string, t.Periods)
	for i := range dates {
		dates[i] = monthDate(first, i).Format(time.DateOnly)
	}
	return dates, nil
}

func (t Terms) assumptions() []string {
	out := []string{"ESTIMATED", "START_INCLUSIVE_END_EXCLUSIVE"}
	switch t.DayCount {
	case "":
		out = append(out, "ASSUMED_ACT/365")
	case "30/360":
		out = append(out, "EUROPEAN_30E/360")
	}
	if t.AnnualRate == nil {
		out = append(out, "UNKNOWN_RATE_EXCLUDED")
	}
	return out
}

func (t Terms) rounding() money.Rounding {
	if t.Rounding == "HALF_EVEN" {
		return money.HalfEven
	}
	return money.HalfUp
}

func (t Terms) timing() money.RoundingTiming {
	if t.Timing == "DAILY" {
		return money.Daily
	}
	return money.PerPeriod
}

func (t Terms) basis() int64 {
	switch t.DayCount {
	case "30/360":
		return 360
	case "ACT/366":
		return 366
	default:
		return 365
	}
}

func (t Terms) days(start, end string) int64 {
	from, _ := time.Parse(time.DateOnly, start)
	to, _ := time.Parse(time.DateOnly, end)
	if t.DayCount == "30/360" {
		return int64(360*(to.Year()-from.Year()) + 30*(int(to.Month())-int(from.Month())) +
			min(30, to.Day()) - min(30, from.Day()))
	}
	return (to.Unix() - from.Unix()) / 86400
}

func (t Terms) rateAt(date string) (*money.Decimal, int) {
	i, found := slices.BinarySearchFunc(t.RateChanges, date, func(c RateChange, d string) int {
		return strings.Compare(c.EffectiveFrom, d)
	})
	if found {
		i++
	}
	if i == 0 {
		return t.AnnualRate, i
	}
	return &t.RateChanges[i-1].AnnualRate, i
}

func (t Terms) segments(principal money.Money, start, end string) []money.InterestSegment {
	rate, next := t.rateAt(start)
	var out []money.InterestSegment
	for start < end {
		stop := end
		if next < len(t.RateChanges) {
			stop = min(stop, t.RateChanges[next].EffectiveFrom)
		}
		s := money.InterestSegment{Principal: principal, Days: t.days(start, stop), DaysInYear: t.basis()}
		if rate != nil {
			s.AnnualRate = *rate
		}
		out = append(out, s)
		start = stop
		if stop < end {
			rate = &t.RateChanges[next].AnnualRate
			next++
		}
	}
	return out
}
