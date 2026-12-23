package financehttp

import (
	"context"
	"net/url"
	"time"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/httpx"
)

func pageFilter(q url.Values) (daily.Filter, error) {
	size, err := httpx.PageLimit(q)
	if err != nil {
		return daily.Filter{}, err
	}
	return daily.Filter{Limit: size, Cursor: q.Get("cursor"), Kind: q.Get("kind")}, nil
}

func catalogFilter(raw string, archives bool) (daily.Filter, error) {
	allowed := []string{"limit", "cursor", "kind"}
	if archives {
		allowed = append(allowed, "include_archived")
	}
	q, err := httpx.QueryValues(raw, allowed...)
	if err != nil {
		return daily.Filter{}, err
	}
	f, err := pageFilter(q)
	if err != nil {
		return daily.Filter{}, err
	}
	switch q.Get("include_archived") {
	case "true":
		f.IncludeArchived = true
	case "", "false":
	default:
		return daily.Filter{}, httpx.QueryField("include_archived")
	}
	return f, nil
}

func operationFilter(raw string, paged bool) (daily.OperationFilter, error) {
	allowed := []string{
		"kind", "from", "to", "account_id", "purchase_id", "system_code", "user_category_id", "q", "necessity",
	}
	if paged {
		allowed = append(allowed, "limit", "cursor")
	}
	q, err := httpx.QueryValues(raw, allowed...)
	if err != nil {
		return daily.OperationFilter{}, err
	}
	page, err := pageFilter(q)
	if err != nil {
		return daily.OperationFilter{}, err
	}
	f := daily.OperationFilter{
		Filter: page, From: q.Get("from"), To: q.Get("to"), AccountID: q.Get("account_id"), PurchaseID: q.Get("purchase_id"),
		SystemCode: q.Get("system_code"), UserCategoryID: q.Get("user_category_id"), Query: q.Get("q"),
	}
	if q.Has("necessity") {
		value := q.Get("necessity")
		if value != "true" && value != "false" {
			return daily.OperationFilter{}, httpx.QueryField("necessity")
		}
		required := value == "true"
		f.Necessity = &required
	}
	return f, nil
}

func (h handlers) listOperations(r request) (httpx.Response, error) {
	f, err := operationFilter(r.URL.RawQuery, true)
	if err != nil {
		return httpx.Response{}, err
	}
	page, err := h.service.ListOperations(r.Context(), r.actor, f)
	return httpx.OK(page), err
}

func (h handlers) summary(r request) (httpx.Response, error) {
	f, err := operationFilter(r.URL.RawQuery, false)
	if err != nil {
		return httpx.Response{}, err
	}
	totals, err := h.service.Summary(r.Context(), r.actor, f)
	return httpx.OK(totals), err
}

func listByID[T any](get func(context.Context, identity.Principal, string, daily.Filter) (daily.Page[T], error)) endpoint {
	return func(r request) (httpx.Response, error) {
		q, err := httpx.QueryValues(r.URL.RawQuery, "limit", "cursor")
		if err != nil {
			return httpx.Response{}, err
		}
		f, err := pageFilter(q)
		if err != nil {
			return httpx.Response{}, err
		}
		page, err := get(r.Context(), r.actor, r.id, f)
		return httpx.OK(page), err
	}
}

type historicalBalance struct {
	AccountID string      `json:"account_id"`
	AsOf      string      `json:"as_of"`
	KnownAt   *time.Time  `json:"known_at,omitempty"`
	Balance   money.Money `json:"balance"`
	Negative  bool        `json:"negative"`
}

func (h handlers) historicalBalance(r request) (httpx.Response, error) {
	q, err := httpx.QueryValues(r.URL.RawQuery, "as_of", "known_at")
	if err != nil {
		return httpx.Response{}, err
	}
	if !ledger.ValidDate(q.Get("as_of")) {
		return httpx.Response{}, httpx.QueryField("as_of")
	}
	out := historicalBalance{AccountID: r.id, AsOf: q.Get("as_of")}
	if q.Has("known_at") {
		stamp, err := time.Parse(time.RFC3339Nano, q.Get("known_at"))
		if err != nil {
			return httpx.Response{}, httpx.QueryField("known_at")
		}
		utc := stamp.UTC()
		out.KnownAt = &utc
	}
	out.Balance, err = h.service.HistoricalBalance(
		r.Context(),
		r.actor,
		r.id,
		out.AsOf,
		out.KnownAt,
	)
	out.Negative = out.Balance.Kopecks() < 0
	return httpx.OK(out), err
}
