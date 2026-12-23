package analytics

import (
	"context"
	"time"

	"FinanceHelperBackend/internal/analytics/actuals"
	"FinanceHelperBackend/internal/analytics/indicators"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
)

type Reader interface {
	CheckFilter(context.Context, actuals.Filter) error
	Months(context.Context, time.Time, time.Time, actuals.Filter) ([]Month, error)
	Indicators(context.Context, time.Time, actuals.Report) (indicators.Report, error)
}

type Work interface {
	View(context.Context, identity.Principal, func(context.Context, Reader) error) error
}

type Service struct{ work Work }

func New(work Work) *Service { return &Service{work: work} }

const timeMonth = "2006-01"

func parseMonth(period string) (time.Time, error) {
	t, err := time.Parse(timeMonth, period)
	if err != nil || t.Year() == 0 {
		return time.Time{}, daily.ErrInvalid
	}
	return t, nil
}

func (s *Service) Overview(ctx context.Context, p identity.Principal, period string) (Overview, error) {
	month, err := parseMonth(period)
	if err != nil {
		return Overview{}, err
	}
	var overview Overview
	err = s.work.View(ctx, p, func(ctx context.Context, r Reader) error {
		months, err := r.Months(ctx, month, month, actuals.Filter{})
		if err != nil {
			return err
		}
		m := months[0]
		k, err := r.Indicators(ctx, month, m.Actual)
		if err != nil {
			return err
		}
		f, err := savedForecast(ctx, r, m)
		if err != nil {
			return err
		}
		overview = Overview{Month: m, KPIs: k, Forecast: f}
		return nil
	})
	if err != nil {
		return Overview{}, err
	}
	return overview, nil
}

func (s *Service) KPIs(ctx context.Context, p identity.Principal, period string) (KPIs, error) {
	o, err := s.Overview(ctx, p, period)
	if err != nil {
		return KPIs{}, err
	}
	return KPIs{Period: period, KPIs: o.KPIs, Freshness: o.Month.Freshness}, nil
}

type forecastReader interface {
	SavedForecast(context.Context, Month) (Forecast, error)
}

func savedForecast(ctx context.Context, r Reader, m Month) (Forecast, error) {
	if f, ok := r.(forecastReader); ok {
		return f.SavedForecast(ctx, m)
	}
	return Forecast{Status: "UNAVAILABLE", Reason: "NO_FORECAST"}, nil
}

func (s *Service) Accuracy(ctx context.Context, p identity.Principal, period string) (Accuracy, error) {
	month, err := parseMonth(period)
	if err != nil {
		return Accuracy{}, err
	}
	out := Accuracy{Period: period}
	err = s.work.View(ctx, p, func(ctx context.Context, r Reader) error {
		months, err := r.Months(ctx, month, month, actuals.Filter{})
		if err != nil {
			return err
		}
		out.Forecast, err = savedForecast(ctx, r, months[0])
		return err
	})
	if err != nil {
		return Accuracy{}, err
	}
	return out, nil
}

func (q Query) window() (time.Time, time.Time, error) {
	start, err := parseMonth(q.From)
	if err != nil {
		return time.Time{}, time.Time{}, err
	}
	end, err := parseMonth(q.To)
	if err != nil || start.After(end) || !end.Before(start.AddDate(0, 120, 0)) || q.Limit < 1 || q.Limit > 12 {
		return time.Time{}, time.Time{}, daily.ErrInvalid
	}
	if q.Cursor != "" {
		c, err := parseMonth(q.Cursor)
		if err != nil || c.Before(start) || !c.Before(end) {
			return time.Time{}, time.Time{}, daily.ErrInvalid
		}
		start = c.AddDate(0, 1, 0)
	}
	f := q.Filter
	if f.AccountID != "" && !ledger.ValidID(f.AccountID) ||
		f.UserCategoryID != "" && (!ledger.ValidID(f.UserCategoryID) || f.SystemCode != "") {
		return time.Time{}, time.Time{}, daily.ErrInvalid
	}
	return start, end, nil
}

func (s *Service) Monthly(ctx context.Context, p identity.Principal, q Query) (daily.Page[Month], error) {
	var result daily.Page[Month]
	if q.Limit == 0 {
		q.Limit = 6
	}
	start, end, err := q.window()
	if err != nil {
		return result, err
	}
	err = s.work.View(ctx, p, func(ctx context.Context, r Reader) error {
		if err := r.CheckFilter(ctx, q.Filter); err != nil {
			return err
		}
		last := start.AddDate(0, q.Limit-1, 0)
		more := last.Before(end)
		if !more {
			last = end
		}
		months, err := r.Months(ctx, start, last, q.Filter)
		if err != nil {
			return err
		}
		page := daily.Page[Month]{Items: months}
		if more {
			page.Pagination = daily.Pagination{HasMore: true, NextCursor: last.Format(timeMonth)}
		}
		result = page
		return nil
	})
	if err != nil {
		return daily.Page[Month]{}, err
	}
	return result, nil
}
