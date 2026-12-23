package planninghttp

import (
	"context"

	"github.com/go-chi/chi/v5"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/planning/application/funds"
	"FinanceHelperBackend/internal/platform/httpx"
)

type FundsService interface {
	List(context.Context, identity.Principal, daily.Filter) (daily.Page[funds.Goal], error)
	Get(context.Context, identity.Principal, string) (funds.Goal, error)
	Reserve(context.Context, identity.Principal) (funds.Reserve, error)
	History(context.Context, identity.Principal, string, daily.Filter) (daily.Page[funds.Revision], error)

	Create(context.Context, identity.Principal, daily.Metadata, funds.CreateInput) (funds.Goal, error)
	Update(context.Context, identity.Principal, daily.Metadata, string, funds.UpdateInput) (funds.Goal, error)
	Allocate(context.Context, identity.Principal, daily.Metadata, string, funds.AllocationInput) (funds.Goal, error)
	Configure(context.Context, identity.Principal, daily.Metadata, funds.ReserveInput) (funds.Reserve, error)
	AllocateReserve(context.Context, identity.Principal, daily.Metadata, funds.AllocationInput) (funds.Reserve, error)
}

func (h routes) funds(r chi.Router, s FundsService) {
	r.Get("/goals", h.Page("list_goals", func(q request, f daily.Filter) (any, error) {
		switch q.Query.Get("include_archived") {
		case "true":
			f.IncludeArchived = true
		case "", "false":
		default:
			return nil, httpx.ErrInvalidQuery
		}
		return s.List(q.Context(), q.Actor, f)
	}, "include_archived"))
	r.Get("/goals/{id}", h.Read("get_goal", func(q request) (any, error) {
		return s.Get(q.Context(), q.Actor, q.ID)
	}))
	r.Post("/goals", h.Create("create_goal", command(s.Create,
		"name", "target_amount", "target_date", "priority", "allocations.account_id", "allocations.amount")))
	r.Patch("/goals/{id}", h.Update("update_goal", change(s.Update, "expected_revision")))
	r.Get("/reserve", h.Read("get_reserve", func(q request) (any, error) {
		return s.Reserve(q.Context(), q.Actor)
	}))
	r.Patch("/reserve", h.Update("configure_reserve", command(s.Configure, "expected_revision")))

	required := []string{"expected_revision", "account_id", "amount"}
	r.Post("/goals/{id}/allocations", h.Update("allocate_goal", change(s.Allocate, required...)))
	r.Post("/reserve/allocations", h.Update("allocate_reserve", command(s.AllocateReserve, required...)))
	r.Get("/fund-allocations/{id}/revisions", h.Page("fund_allocation_history", func(q request, f daily.Filter) (any, error) {
		return s.History(q.Context(), q.Actor, q.ID, f)
	}))
}
