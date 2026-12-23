package analyticshttp

import (
	"context"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"time"

	"github.com/go-chi/chi/v5"

	"FinanceHelperBackend/internal/analytics/actuals"
	analytics "FinanceHelperBackend/internal/analytics/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	identityhttp "FinanceHelperBackend/internal/identity/transport/http"
	"FinanceHelperBackend/internal/platform/httpx"
)

type Service interface {
	Overview(context.Context, identity.Principal, string) (analytics.Overview, error)
	Monthly(context.Context, identity.Principal, analytics.Query) (daily.Page[analytics.Month], error)
	KPIs(context.Context, identity.Principal, string) (analytics.KPIs, error)
	Accuracy(context.Context, identity.Principal, string) (analytics.Accuracy, error)
}

func RegisterRoutes(r chi.Router, service Service, ew httpx.ErrorWriter) {
	adapter := httpx.Adapter{Module: "analytics", Errors: ew}
	r.Get("/analytics/overview", report(adapter, "overview", month, service.Overview))
	r.Get("/analytics/monthly", report(adapter, "monthly", monthly, service.Monthly))
	r.Get("/analytics/kpis", report(adapter, "kpis", month, service.KPIs))
	r.Get("/analytics/forecast-accuracy", report(adapter, "forecast_accuracy", month, service.Accuracy))
}

func report[Q, R any](adapter httpx.Adapter, name string, parse func(string) (Q, error),
	read func(context.Context, identity.Principal, Q) (R, error),
) http.HandlerFunc {
	return adapter.Wrap(name, func(req *http.Request) (httpx.Response, error) {
		actor, ok := identityhttp.PrincipalFromContext(req.Context())
		if !ok {
			return httpx.Response{}, daily.ErrUnauthorized
		}
		if _, err := httpx.IdempotencyKey(req, false); err != nil {
			return httpx.Response{}, err
		}
		query, err := parse(req.URL.RawQuery)
		if err != nil {
			return httpx.Response{}, err
		}
		out, err := read(req.Context(), actor, query)
		return httpx.OK(out), err
	})
}

func month(raw string) (string, error) {
	q, err := httpx.QueryValues(raw, "month")
	if err != nil {
		return "", err
	}
	if !validMonth(q.Get("month")) {
		return "", httpx.QueryField("month")
	}
	return q.Get("month"), nil
}

func validMonth(s string) bool {
	m, err := time.Parse("2006-01", s)
	return err == nil && m.Year() > 0
}

func monthly(raw string) (analytics.Query, error) {
	q, err := httpx.QueryValues(raw, "from", "to", "cursor", "limit",
		"account_id", "system_code", "user_category_id", "necessity")
	if err != nil {
		return analytics.Query{}, err
	}
	query := analytics.Query{From: q.Get("from"), To: q.Get("to"), Cursor: q.Get("cursor"), Limit: 6}
	start, fromErr := time.Parse("2006-01", query.From)
	end, toErr := time.Parse("2006-01", query.To)
	if fromErr != nil || start.Year() < 1 {
		return analytics.Query{}, httpx.QueryField("from")
	}
	if toErr != nil || end.Before(start) || !end.Before(start.AddDate(10, 0, 0)) {
		return analytics.Query{}, httpx.QueryField("to")
	}
	if q.Has("cursor") && (!validMonth(query.Cursor) || query.Cursor < query.From || query.Cursor >= query.To) {
		return analytics.Query{}, httpx.QueryField("cursor")
	}
	if q.Has("limit") {
		query.Limit, err = httpx.PageLimit(q)
		if err != nil || query.Limit > 12 || strconv.Itoa(query.Limit) != q.Get("limit") {
			return analytics.Query{}, httpx.QueryField("limit")
		}
	}
	query.Filter, err = filters(q)
	return query, err
}

var categoryCode = regexp.MustCompile(`^[A-Z][A-Z0-9_]{0,63}$`)

func filters(q url.Values) (actuals.Filter, error) {
	f := actuals.Filter{
		AccountID: q.Get("account_id"), SystemCode: q.Get("system_code"), UserCategoryID: q.Get("user_category_id"),
	}
	switch {
	case q.Has("account_id") && !ledger.ValidID(f.AccountID):
		return actuals.Filter{}, httpx.QueryField("account_id")
	case q.Has("user_category_id") && !ledger.ValidID(f.UserCategoryID):
		return actuals.Filter{}, httpx.QueryField("user_category_id")
	case q.Has("system_code") && (!categoryCode.MatchString(f.SystemCode) || q.Has("user_category_id")):
		return actuals.Filter{}, httpx.QueryField("system_code")
	}
	if v := q.Get("necessity"); v != "" {
		if v != "true" && v != "false" {
			return actuals.Filter{}, httpx.QueryField("necessity")
		}
		necessary := v == "true"
		f.Necessary = &necessary
	}
	return f, nil
}
