package calendarhttp

import (
	"context"

	"FinanceHelperBackend/internal/calendar/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/httpx"
)

func list[T any](
	get func(context.Context, identity.Principal, application.Filter) (daily.Page[T], error),
	occurrences bool,
) endpoint {
	return func(q request) (any, error) {
		f, err := filter(q.URL.RawQuery, occurrences)
		if err != nil {
			return nil, err
		}
		return get(q.Context(), q.actor, f)
	}
}

func filter(raw string, occurrences bool) (application.Filter, error) {
	allowed := []string{"limit", "cursor", "direction", "status"}
	if occurrences {
		allowed = append(allowed, "from", "to", "kind", "account_id", "recurrence_id", "debt_id", "goal_id")
	}
	q, err := httpx.QueryValues(raw, allowed...)
	if err != nil {
		return application.Filter{}, err
	}
	if occurrences && (!q.Has("from") || !q.Has("to")) {
		return application.Filter{}, httpx.ErrInvalidQuery
	}
	limit, err := httpx.PageLimit(q)
	if err != nil {
		return application.Filter{}, err
	}
	return application.Filter{
		Limit: limit, Cursor: q.Get("cursor"), Direction: q.Get("direction"), Status: q.Get("status"),
		From: q.Get("from"), To: q.Get("to"), Kind: q.Get("kind"), AccountID: q.Get("account_id"),
		RecurrenceID: q.Get("recurrence_id"), DebtID: q.Get("debt_id"), GoalID: q.Get("goal_id"),
	}, nil
}
