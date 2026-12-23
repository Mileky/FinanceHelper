package plancalc

import (
	"slices"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/platform/validation"
)

func allocationOrder(order []string) ([]string, error) {
	defaults := []string{reserve, debtExtra, goals, Discretionary}
	if order == nil {
		return defaults, nil
	}
	if len(order) != len(defaults) {
		return nil, validation.Field(ErrInvalid, "order", validation.OutOfRange)
	}
	for i, kind := range order {
		if !slices.Contains(defaults, kind) {
			return nil, validation.Field(ErrInvalid, validation.Index("order", i), validation.Invalid)
		}
		if slices.Contains(order[:i], kind) {
			return nil, validation.Field(ErrInvalid, validation.Index("order", i), validation.Duplicate)
		}
	}
	return order, nil
}

func indexOverrides(in Input, edits []Override) (map[string]int, error) {
	index := make(map[string]int, len(edits))
	for i, edit := range edits {
		if _, ok := index[edit.Month]; ok {
			return nil, validation.Field(ErrInvalid, validation.Index("overrides", i)+".month", validation.Duplicate)
		}
		if !slices.ContainsFunc(in.Months, func(m MonthInput) bool { return m.Month == edit.Month }) {
			code := validation.OutOfRange
			if month, err := time.Parse("2006-01", edit.Month); err != nil || month.Year() < 1 {
				code = validation.InvalidMonth
			}
			return nil, validation.Field(ErrInvalid, validation.Index("overrides", i)+".month", code)
		}
		if err := edit.validate(in.Reserve.Enabled); err != nil {
			return nil, validation.Prefix(err, validation.Index("overrides", i))
		}
		if err := edit.validateTargets(in.Debts); err != nil {
			return nil, validation.Prefix(err, validation.Index("overrides", i))
		}
		index[edit.Month] = i
	}
	return index, nil
}

func (edit Override) validateTargets(debts []DebtBasis) error {
	if edit.DebtTargets == nil {
		return nil
	}
	if len(edit.DebtTargets) == 0 || len(edit.DebtTargets) > len(debts) || edit.DebtExtra == nil {
		return validation.Field(ErrInvalid, "debt_targets", validation.Mismatch)
	}
	seen := make(map[string]bool, len(edit.DebtTargets))
	left := edit.DebtExtra.Kopecks()
	for i, t := range edit.DebtTargets {
		if seen[t.DebtID] || !slices.ContainsFunc(debts, func(d DebtBasis) bool { return d.DebtID == t.DebtID }) {
			return validation.Field(ErrInvalid, validation.Index("debt_targets", i)+".debt_id", validation.Invalid)
		}
		seen[t.DebtID] = true
		if !t.Amount.IsPositive() || t.Amount.Kopecks() > left {
			return validation.Field(ErrInvalid, validation.Index("debt_targets", i)+".amount", validation.Mismatch)
		}
		left -= t.Amount.Kopecks()
	}
	if left != 0 {
		return validation.Field(ErrInvalid, "debt_extra", validation.Mismatch)
	}
	return nil
}

func (edit Override) validate(reserveEnabled bool) error {
	for _, item := range []struct {
		field  string
		amount *money.Money
	}{
		{"min_free", edit.MinFree}, {"income", edit.Income}, {"essential", edit.Essential},
		{"discretionary", edit.Discretionary}, {"reserve", edit.Reserve}, {"debt_extra", edit.DebtExtra},
	} {
		if item.amount != nil && item.amount.Kopecks() < 0 {
			return validation.Field(ErrInvalid, item.field, validation.NonNegative)
		}
	}
	if !reserveEnabled && edit.Reserve != nil && edit.Reserve.IsPositive() {
		return validation.Field(ErrInvalid, "reserve", validation.Mismatch)
	}
	return nil
}

func (m *projectionMonth) setContributions(ids map[string]int) error {
	m.contributions = make(map[string]money.Money, len(m.override.Goals))
	for i, c := range m.override.Goals {
		if _, ok := ids[c.GoalID]; !ok {
			return validation.Field(ErrInvalid, validation.Index("goals", i)+".goal_id", validation.Invalid)
		}
		if _, duplicate := m.contributions[c.GoalID]; duplicate {
			return validation.Field(ErrInvalid, validation.Index("goals", i)+".goal_id", validation.Duplicate)
		}
		if c.Amount.Kopecks() < 0 {
			return validation.Field(ErrInvalid, validation.Index("goals", i)+".amount", validation.NonNegative)
		}
		m.contributions[c.GoalID] = c.Amount
	}
	return nil
}

func (edit GoalOverride) validate() error {
	switch {
	case edit.Priority != nil && (*edit.Priority < 1 || *edit.Priority > 100):
		return validation.Field(ErrInvalid, "priority", validation.OutOfRange)
	case edit.TargetAmount != nil && !edit.TargetAmount.IsPositive():
		return validation.Field(ErrInvalid, "target_amount", validation.Positive)
	case edit.TargetDate != nil:
		d, err := time.Parse(time.DateOnly, *edit.TargetDate)
		if err != nil || d.Year() < 1 || d.IsZero() {
			return validation.Field(ErrInvalid, "target_date", validation.InvalidDate)
		}
	}
	return nil
}
