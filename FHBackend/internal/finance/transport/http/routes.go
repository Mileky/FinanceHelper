package financehttp

import (
	"context"
	"net/http"

	"github.com/go-chi/chi/v5"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	identityhttp "FinanceHelperBackend/internal/identity/transport/http"
	"FinanceHelperBackend/internal/platform/httpx"
	"FinanceHelperBackend/internal/platform/validation"
)

type request struct {
	*http.Request
	actor identity.Principal
	meta  daily.Metadata
	id    string
}

type endpoint func(request) (httpx.Response, error)
type handlers struct{ service *daily.Service }

func RegisterRoutes(r chi.Router, service *daily.Service, ew httpx.ErrorWriter) {
	adapter := httpx.Adapter{Module: "finance", Errors: ew}
	route := func(name string, handle endpoint) http.HandlerFunc {
		return adapter.Wrap(name, authenticated(handle))
	}
	h := handlers{service: service}
	r.Get("/accounts", route("accounts", list(service.Accounts, true)))
	r.Post("/accounts", route("create_account", keyed(create(service.CreateAccount,
		"name", "kind", "opening_date", "opening_balance"))))
	r.Get("/accounts/{id}", route("account", detail(service.Account)))
	r.Patch("/accounts/{id}", route("update_account", update(service.UpdateAccount, "expected_revision")))
	r.Post("/accounts/{id}/archive", route("archive_account", update(service.ArchiveAccount, "expected_revision")))
	r.Post("/accounts/{id}/reconcile", route("reconcile_account", keyed(h.reconcile)))
	r.Get("/accounts/{id}/balance", route("historical_balance", h.historicalBalance))
	r.Get("/accounts/{id}/movements", route("account_movements", listByID(service.AccountMovements)))

	r.Get("/operations", route("operations", h.listOperations))
	r.Get("/operations/summary", route("operation_summary", h.summary))
	r.Post("/operations", route("create_operation", keyed(h.createOperation)))
	r.Get("/operations/{id}", route("operation", detail(service.GetOperation)))
	r.Patch("/operations/{id}", route("update_operation", keyed(update(service.UpdateOperation, "expected_revision"))))
	r.Delete("/operations/{id}", route("delete_operation", keyed(byRevision(service.DeleteOperation))))
	r.Get("/operations/{id}/revisions", route("revisions", listByID(service.Revisions)))
	r.Post("/operations/{id}/refunds", route("refund", keyed(h.refund)))
	r.Post("/transfers", route("create_transfer", keyed(h.transfer)))
	r.Get("/transfers/{id}", route("transfer", h.getTransfer))

	r.Get("/categories/system", route("system_categories", list(service.SystemCategories, false)))
	r.Get("/categories/user", route("user_categories", list(service.UserCategories, true)))
	r.Get("/categories/user/{id}", route("user_category", detail(service.UserCategory)))
	r.Post("/categories/user", route("create_category", create(service.CreateCategory, "name", "kind", "system_code")))
	r.Put("/categories/user/{id}", route("update_category", update(service.UpdateCategory,
		"expected_revision", "name", "kind", "system_code")))
	r.Delete("/categories/user/{id}", route("archive_category", byRevision(service.ArchiveCategory)))

	r.Get("/classification-rules", route("rules", list(service.Rules, false)))
	r.Get("/classification-rules/{id}", route("rule", detail(service.Rule)))
	r.Post("/classification-rules", route("create_rule", create(service.CreateRule, "user_category_id", "priority")))
	r.Put("/classification-rules/{id}", route("update_rule", update(service.UpdateRule,
		"expected_revision", "user_category_id", "priority")))
	r.Delete("/classification-rules/{id}", route("disable_rule", byRevision(service.DisableRule)))
	r.Post("/classification-rules/suggest", route("suggest_category", h.suggest))
}

func authenticated(handle endpoint) httpx.Handler {
	return func(r *http.Request) (httpx.Response, error) {
		p, ok := identityhttp.PrincipalFromContext(r.Context())
		if !ok {
			return httpx.Response{}, daily.ErrUnauthorized
		}
		id := chi.URLParam(r, "id")
		if id != "" && !ledger.ValidID(id) {
			return httpx.Response{}, daily.ErrNotFound
		}
		key, err := httpx.IdempotencyKey(r, false)
		if err != nil {
			return httpx.Response{}, err
		}
		meta := daily.Metadata{Key: key, RequestID: httpx.RequestIDFromContext(r.Context())}
		return handle(request{Request: r, actor: p, meta: meta, id: id})
	}
}

func keyed(handle endpoint) endpoint {
	return func(r request) (httpx.Response, error) {
		if r.meta.Key == "" {
			return httpx.Response{}, httpx.ErrInvalidIdempotencyKey
		}
		return handle(r)
	}
}

func detail[T any](get func(context.Context, identity.Principal, string) (T, error)) endpoint {
	return func(r request) (httpx.Response, error) {
		item, err := get(r.Context(), r.actor, r.id)
		return httpx.OK(item), err
	}
}

func list[T any](
	get func(context.Context, identity.Principal, daily.Filter) (daily.Page[T], error),
	archives bool,
) endpoint {
	return func(r request) (httpx.Response, error) {
		f, err := catalogFilter(r.URL.RawQuery, archives)
		if err != nil {
			return httpx.Response{}, err
		}
		page, err := get(r.Context(), r.actor, f)
		return httpx.OK(page), err
	}
}

func create[In, Out any](
	run func(context.Context, identity.Principal, daily.Metadata, In) (Out, error),
	required ...string,
) endpoint {
	return func(r request) (httpx.Response, error) {
		in, err := httpx.DecodeCommand[In](r.Request, required...)
		if err != nil {
			return httpx.Response{}, err
		}
		item, err := run(
			r.Context(),
			r.actor,
			r.meta,
			in,
		)
		return httpx.Created(item), err
	}
}

func (h handlers) reconcile(r request) (httpx.Response, error) {
	var in daily.ReconcileAccount
	fields, err := httpx.DecodeCommandFields(r.Request, &in, "expected_revision", "actual_balance")
	if err != nil {
		return httpx.Response{}, err
	}
	if fields["business_date"] && in.BusinessDate == "" {
		return httpx.Response{}, validation.Field(daily.ErrInvalid, "business_date", validation.InvalidDate)
	}
	result, err := h.service.ReconcileAccount(r.Context(), r.actor, r.meta, r.id, in)
	return httpx.OK(result), err
}

func update[In, Out any](
	run func(context.Context, identity.Principal, daily.Metadata, string, In) (Out, error),
	required ...string,
) endpoint {
	return func(r request) (httpx.Response, error) {
		in, err := httpx.DecodeCommand[In](r.Request, required...)
		if err != nil {
			return httpx.Response{}, err
		}
		item, err := run(
			r.Context(),
			r.actor,
			r.meta,
			r.id,
			in,
		)
		return httpx.OK(item), err
	}
}

type revisionRequest struct {
	Expected int64 `json:"expected_revision"`
}

func byRevision[T any](
	run func(context.Context, identity.Principal, daily.Metadata, string, int64) (T, error),
) endpoint {
	return func(r request) (httpx.Response, error) {
		in, err := httpx.DecodeCommand[revisionRequest](r.Request, "expected_revision")
		if err != nil {
			return httpx.Response{}, err
		}
		item, err := run(
			r.Context(),
			r.actor,
			r.meta,
			r.id,
			in.Expected,
		)
		return httpx.OK(item), err
	}
}
