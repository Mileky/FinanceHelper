package planninghttp

import (
	"context"
	"net/http"

	"github.com/go-chi/chi/v5"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/planning/application/budgets"
	"FinanceHelperBackend/internal/platform/httpx"
	"FinanceHelperBackend/internal/platform/validation"
)

type Service interface {
	Summary(context.Context, identity.Principal, string) (budgets.Summary, error)
	Save(context.Context, identity.Principal, daily.Metadata, string, budgets.SaveInput) (budgets.Version, error)
	Confirm(context.Context, identity.Principal, daily.Metadata, string, budgets.ConfirmInput) (budgets.Version, error)
	History(context.Context, identity.Principal, string, daily.Filter) (daily.Page[budgets.Version], error)
	Proposal(context.Context, identity.Principal, string) (budgets.Proposal, error)
}

func RegisterRoutes(r chi.Router, service Service, ew httpx.ErrorWriter) {
	h := newRoutes(ew)
	const month = "/budgets/{month}"
	r.Get(month, h.Read("budget_summary", func(q request) (any, error) {
		return service.Summary(q.Context(), q.Actor, q.Month)
	}))
	r.Put(month, h.Update("save_budget_draft", func(q request) (any, error) {
		in, err := decodeDraft(q.Request)
		if err != nil {
			return nil, err
		}
		return service.Save(q.Context(), q.Actor, q.Meta, q.Month, in)
	}))
	r.Post(month+"/confirm", h.Update("confirm_budget", func(q request) (any, error) {
		in, err := httpx.DecodeCommand[budgets.ConfirmInput](q.Request, "expected_revision")
		if err != nil {
			return nil, err
		}
		return service.Confirm(q.Context(), q.Actor, q.Meta, q.Month, in)
	}))
	r.Get(month+"/versions", h.Page("budget_versions", func(q request, f daily.Filter) (any, error) {
		return service.History(q.Context(), q.Actor, q.Month, f)
	}))
	r.Get(month+"/proposal", h.Read("budget_proposal", func(q request) (any, error) {
		return service.Proposal(q.Context(), q.Actor, q.Month)
	}))
}

type draftRequest struct {
	ExpectedRevision int64     `json:"expected_revision"`
	TotalLimit       capAmount `json:"total_limit"`
	Limits           []struct {
		Category struct {
			SystemCode     *string `json:"system_code"`
			UserCategoryID *string `json:"user_category_id"`
		} `json:"category"`
		Amount *capAmount `json:"amount"`
	} `json:"limits"`
}

type capAmount struct{ money.Money }

func (a *capAmount) UnmarshalJSON(data []byte) error {
	if string(data) == `"-0.00"` {
		return money.ErrFormat
	}
	return a.Money.UnmarshalJSON(data)
}

func decodeDraft(req *http.Request) (budgets.SaveInput, error) {
	in, err := httpx.DecodeCommand[draftRequest](req, "expected_revision", "total_limit", "limits")
	if err != nil {
		return budgets.SaveInput{}, err
	}
	draft := budgets.SaveInput{
		ExpectedRevision: in.ExpectedRevision, TotalLimit: in.TotalLimit.Money,
		Limits: make([]budgets.LimitInput, len(in.Limits)),
	}
	for i, limit := range in.Limits {
		code, id := limit.Category.SystemCode, limit.Category.UserCategoryID
		if limit.Amount == nil {
			return budgets.SaveInput{}, validation.Field(daily.ErrInvalid, validation.Index("limits", i)+".amount", validation.Required)
		}
		if (code == nil) == (id == nil) {
			return budgets.SaveInput{}, validation.Field(daily.ErrInvalid, validation.Index("limits", i)+".category", validation.Invalid)
		}
		var ref daily.CategoryRef
		if code != nil {
			ref.SystemCode = *code
		} else {
			ref.UserCategoryID = *id
		}
		draft.Limits[i] = budgets.LimitInput{Category: ref, Amount: limit.Amount.Money}
	}
	return draft, nil
}
