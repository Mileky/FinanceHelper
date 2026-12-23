package budgets

import (
	"math/big"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
)

const (
	nearLimit = "NEAR_LIMIT"
	reached   = "REACHED"
	exceeded  = "EXCEEDED"
)

func buildSummary(month string, state State, actual Actuals, at time.Time) (Summary, error) {
	s := Summary{
		Month: month, UpdatedAt: at, Approved: summaryVersion(state.Approved),
		Total:      Progress{Actual: actual.Total, Status: "UNSET"},
		Categories: []CategoryProgress{},
	}
	if state.Latest != nil {
		s.Revision = state.Latest.Revision
		if state.Latest.Status == Draft {
			s.Draft = summaryVersion(state.Latest)
		}
	}
	if s.Approved == nil {
		return s, nil
	}

	total, err := Measure(s.Approved.TotalLimit, actual.Total)
	if err != nil {
		return Summary{}, err
	}
	s.Total = total
	for _, limit := range s.Approved.Limits {
		category := limit.Category
		spent := actual.System[category.SystemCode]
		if category.UserCategoryID != "" {
			spent = actual.User[category.UserCategoryID]
		}
		p, err := Measure(limit.Amount, spent)
		if err != nil {
			return Summary{}, err
		}
		s.Categories = append(s.Categories, CategoryProgress{Category: category, Progress: p})
	}
	return s, nil
}

func summaryVersion(v *Version) *Version {
	if v == nil {
		return nil
	}
	version := *v
	version.Limits = append([]Limit{}, v.Limits...)
	version.Warnings = planWarnings(version)
	return &version
}

func Measure(limit, actual money.Money) (Progress, error) {
	remaining, err := limit.Sub(actual)
	if err != nil {
		return Progress{}, err
	}
	p := Progress{Limit: &limit, Actual: actual, Remaining: &remaining}
	if limit.IsZero() {
		p.Status = "ZERO_LIMIT"
		if actual.IsPositive() {
			p.Status = exceeded
		}
		return p, nil
	}

	percent := big.NewRat(actual.Kopecks(), limit.Kopecks())
	percent.Mul(percent, big.NewRat(100, 1))
	switch {
	case actual.Compare(limit) > 0:
		p.Status = exceeded
	case actual == limit:
		p.Status = reached
	case percent.Cmp(big.NewRat(80, 1)) >= 0:
		p.Status = nearLimit
	default:
		p.Status = "OK"
	}
	text := percent.FloatString(2)
	if text == "-0.00" {
		text = "0.00"
	}
	p.UsagePercent = &text
	return p, nil
}

func planWarnings(v Version) []string {
	parents := make(map[string]bool)
	for _, l := range v.Limits {
		if l.Category.UserCategoryID == "" {
			parents[l.Category.SystemCode] = true
		}
	}
	left := v.TotalLimit.Kopecks()
	for _, l := range v.Limits {
		if l.Category.UserCategoryID != "" && parents[l.Category.SystemCode] {
			continue
		}
		if l.Amount.Kopecks() > left {
			return []string{"CATEGORY_LIMITS_EXCEED_TOTAL"}
		}
		left -= l.Amount.Kopecks()
	}
	return []string{}
}

func thresholdLevels(s Summary) map[string]string {
	levels := make(map[string]string)
	record := func(key string, p Progress) {
		switch p.Status {
		case nearLimit, reached, exceeded:
			levels[key] = p.Status
		}
	}
	record("total", s.Total)
	for _, c := range s.Categories {
		key := "system:" + c.Category.SystemCode
		if id := c.Category.UserCategoryID; id != "" {
			key = "user:" + id
		}
		record(key, c.Progress)
	}
	return levels
}
