package planninghttp

import (
	"context"

	"github.com/go-chi/chi/v5"

	"FinanceHelperBackend/internal/finance/application/daily"
	financehttp "FinanceHelperBackend/internal/finance/transport/http"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/httpx"
)

type request = financehttp.BoundRequest
type endpoint = financehttp.Endpoint

type routes struct{ financehttp.Binder }

func newRoutes(ew httpx.ErrorWriter) routes {
	return routes{Binder: financehttp.NewBinder("planning", ew)}
}

func RegisterPlanningRoutes(r chi.Router, funds FundsService, plans PlanService, ew httpx.ErrorWriter) {
	h := newRoutes(ew)
	h.funds(r, funds)
	h.plans(r, plans)
}

func command[T, R any](run func(context.Context, identity.Principal, daily.Metadata, T) (R, error), fields ...string) endpoint {
	return func(q request) (any, error) {
		in, err := httpx.DecodeCommand[T](q.Request, fields...)
		if err != nil {
			return nil, err
		}
		return run(q.Context(), q.Actor, q.Meta, in)
	}
}

func change[T, R any](run func(context.Context, identity.Principal, daily.Metadata, string, T) (R, error), fields ...string) endpoint {
	return func(q request) (any, error) {
		in, err := httpx.DecodeCommand[T](q.Request, fields...)
		if err != nil {
			return nil, err
		}
		return run(q.Context(), q.Actor, q.Meta, q.ID, in)
	}
}
