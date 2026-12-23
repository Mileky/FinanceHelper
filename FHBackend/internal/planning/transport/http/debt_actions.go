package planninghttp

import (
	"context"

	"github.com/go-chi/chi/v5"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/platform/httpx"
)

type DebtActions interface {
	Redirects(context.Context, identity.Principal, daily.Filter) (daily.Page[plans.Redirect], error)
	Redirect(context.Context, identity.Principal, string) (plans.Redirect, error)
	PreviewDebt(context.Context, identity.Principal, string, bool, plans.ApplyInput) (plans.Application, error)
	ApplyDebt(context.Context, identity.Principal, daily.Metadata, string, bool, plans.ApplyInput) (plans.Application, error)
	DismissRedirect(context.Context, identity.Principal, daily.Metadata, string, plans.ConfirmAction) (plans.Redirect, error)
	CancelProposal(context.Context, identity.Principal, daily.Metadata, string, plans.DecisionInput) (plans.Version, error)
}

func (h routes) debtActions(r chi.Router, s DebtActions) {
	r.Get("/debt-redirects", h.Page("list_debt_redirects", func(q request, f daily.Filter) (any, error) { return s.Redirects(q.Context(), q.Actor, f) }))
	r.Get("/debt-redirects/{id}", h.Read("get_debt_redirect", func(q request) (any, error) { return s.Redirect(q.Context(), q.Actor, q.ID) }))
	r.Post("/debt-redirects/{id}/dismiss", h.Update("dismiss_debt_redirect", change(s.DismissRedirect, "confirm")))
	r.Post("/plans/{id}/cancel", h.Update("cancel_plan_proposal", change(s.CancelProposal, "expected_revision", "confirm")))
	for _, action := range []struct {
		name, preview, apply string
		redirect             bool
	}{
		{"debt_redirect", "/debt-redirects/{id}/preview", "/debt-redirects/{id}/apply", true},
		{"debt_strategy", "/debt-scenarios/{id}/apply/preview", "/debt-scenarios/{id}/apply", false},
	} {
		r.Post(action.preview, h.Read("preview_"+action.name, func(q request) (any, error) {
			in, err := httpx.DecodeCommand[plans.ApplyInput](q.Request)
			if err != nil {
				return nil, err
			}
			return s.PreviewDebt(q.Context(), q.Actor, q.ID, action.redirect, in)
		}))
		r.Post(action.apply, h.Create("apply_"+action.name, func(q request) (any, error) {
			in, err := httpx.DecodeCommand[plans.ApplyInput](q.Request, "confirm")
			if err != nil {
				return nil, err
			}
			return s.ApplyDebt(q.Context(), q.Actor, q.Meta, q.ID, action.redirect, in)
		}))
	}
}
