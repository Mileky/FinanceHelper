package planninghttp

import (
	"context"

	"github.com/go-chi/chi/v5"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/platform/httpx"
	"FinanceHelperBackend/internal/platform/validation"
)

type PlanService interface {
	DebtActions
	Get(context.Context, identity.Principal, string) (plans.Version, error)
	Versions(context.Context, identity.Principal, daily.Filter) (daily.Page[plans.Version], error)
	Progress(context.Context, identity.Principal, string) (plans.Progress, error)
	Scenario(context.Context, identity.Principal, string) (plans.Version, error)
	Scenarios(context.Context, identity.Principal, daily.Filter) (daily.Page[plans.Version], error)
	Compare(context.Context, identity.Principal, string, string) (plans.Comparison, error)
	Preview(context.Context, identity.Principal, plans.PlanInput) (plans.Version, error)
	Recommendations(context.Context, identity.Principal, daily.Filter) (daily.Page[plans.Recommendation], error)

	Propose(context.Context, identity.Principal, daily.Metadata, plans.PlanInput) (plans.Version, error)
	Draft(context.Context, identity.Principal, daily.Metadata, plans.PlanInput) (plans.Version, error)
	SaveScenario(context.Context, identity.Principal, daily.Metadata, plans.PlanInput) (plans.Version, error)
	Approve(context.Context, identity.Principal, daily.Metadata, string, plans.DecisionInput) (plans.Version, error)
	Accept(context.Context, identity.Principal, daily.Metadata, string, plans.DecisionInput) (plans.Version, error)
	Dismiss(context.Context, identity.Principal, daily.Metadata, string, plans.DecisionInput) (plans.Recommendation, error)
}

func (h routes) plans(r chi.Router, s PlanService) {
	h.debtActions(r, s)
	fields := []string{
		"options", "options.horizon", "options.overrides.month", "options.goals.goal_id",
		"options.overrides.debt_targets.debt_id", "options.overrides.debt_targets.amount",
		"options.overrides.goals.goal_id", "options.overrides.goals.amount",
		"options.overrides.category_caps.subject", "options.overrides.category_caps.amount",
	}
	r.Post("/plans/proposals", h.Create("propose_plan", command(s.Propose, fields...)))
	r.Post("/plans/drafts", h.Create("draft_plan", command(s.Draft, fields...)))
	r.Post("/plans/{id}/approve", h.Create("approve_plan", change(s.Approve, "expected_revision", "confirm")))
	r.Post("/scenarios", h.Create("save_scenario", command(s.SaveScenario, append(fields, "name")...)))
	r.Post("/scenarios/preview", h.Read("preview_scenario", func(q request) (any, error) {
		in, err := httpx.DecodeCommand[plans.PlanInput](q.Request, fields...)
		if err != nil {
			return nil, err
		}
		return s.Preview(q.Context(), q.Actor, in)
	}))
	r.Get("/plans/versions", h.Page("list_plans", func(q request, f daily.Filter) (any, error) {
		return s.Versions(q.Context(), q.Actor, f)
	}))
	r.Get("/scenarios", h.Page("list_scenarios", func(q request, f daily.Filter) (any, error) {
		return s.Scenarios(q.Context(), q.Actor, f)
	}))
	r.Get("/plans/{id}", h.Read("get_plan", func(q request) (any, error) {
		return s.Get(q.Context(), q.Actor, q.ID)
	}))
	r.Get("/scenarios/{id}", h.Read("get_scenario", func(q request) (any, error) {
		return s.Scenario(q.Context(), q.Actor, q.ID)
	}))
	r.Get("/plans/{id}/progress", h.Read("plan_progress", func(q request) (any, error) {
		return s.Progress(q.Context(), q.Actor, q.ID)
	}))
	compare := func(q request) (any, error) {
		if !q.Query.Has("left") || !q.Query.Has("right") {
			return nil, httpx.ErrInvalidQuery
		}
		return s.Compare(q.Context(), q.Actor, q.Query.Get("left"), q.Query.Get("right"))
	}
	r.Get("/plans/compare", h.Read("compare_plans", compare, "left", "right"))
	r.Get("/scenarios/compare", h.Read("compare_scenarios", compare, "left", "right"))
	r.Get("/recommendations", h.Page("list_recommendations", func(q request, f daily.Filter) (any, error) {
		return s.Recommendations(q.Context(), q.Actor, f)
	}))
	r.Post("/recommendations/{id}/accept", h.Create("accept_recommendation", change(s.Accept, "expected_revision", "confirm")))
	r.Post("/recommendations/{id}/dismiss", h.Update("dismiss_recommendation", change(s.Dismiss, "expected_revision", "confirm")))
}

func RegisterForecastRoutes(r chi.Router, s *plans.Service, ew httpx.ErrorWriter) {
	h := newRoutes(ew)
	r.Get("/forecasts/current", h.Read("forecast_current", func(q request) (any, error) {
		return s.Outlook(q.Context(), q.Actor)
	}))
	r.Get("/forecasts", h.Page("forecast_history", func(q request, f daily.Filter) (any, error) {
		return s.OutlookHistory(q.Context(), q.Actor, f)
	}))
	r.Post("/forecasts", h.Create("forecast_record", func(q request) (any, error) {
		if q.ContentLength != 0 {
			return nil, validation.Field(daily.ErrInvalid, "body", validation.Unexpected)
		}
		return s.RecordOutlook(q.Context(), q.Actor, q.Meta)
	}))
}
