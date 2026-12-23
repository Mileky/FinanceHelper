package calendarhttp

import (
	"context"
	"net/http"

	"github.com/go-chi/chi/v5"

	"FinanceHelperBackend/internal/calendar/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	identityhttp "FinanceHelperBackend/internal/identity/transport/http"
	"FinanceHelperBackend/internal/platform/httpx"
)

type Service interface {
	Rules(context.Context, identity.Principal, application.Filter) (daily.Page[application.Rule], error)
	Rule(context.Context, identity.Principal, string) (application.Rule, error)
	Create(context.Context, identity.Principal, daily.Metadata, application.RuleSpec) (application.Rule, error)
	Update(context.Context, identity.Principal, daily.Metadata, string, application.UpdateInput) (application.Rule, error)
	Change(context.Context, identity.Principal, daily.Metadata, string, string, application.ChangeInput) (application.Rule, error)

	List(context.Context, identity.Principal, application.Filter) (daily.Page[application.Occurrence], error)
	Occurrence(context.Context, identity.Principal, string) (application.Occurrence, error)
	Match(context.Context, identity.Principal, daily.Metadata, string, application.MatchInput) (application.Occurrence, error)
	Unmatch(context.Context, identity.Principal, daily.Metadata, string, string, int64) (application.Occurrence, error)
	Confirm(context.Context, identity.Principal, daily.Metadata, string, application.ConfirmInput) (application.Occurrence, error)
	Skip(context.Context, identity.Principal, daily.Metadata, string, int64) (application.Occurrence, error)
}

type endpoint func(request) (any, error)
type request struct {
	*http.Request
	actor           identity.Principal
	meta            daily.Metadata
	id, operationID string
}

type revision struct {
	Expected int64 `json:"expected_revision"`
}

func RegisterRoutes(r chi.Router, service Service, ew httpx.ErrorWriter) {
	adapter := httpx.Adapter{Module: "calendar", Errors: ew}
	adapt := func(name string, handle endpoint, success func(any) httpx.Response) http.HandlerFunc {
		return adapter.Wrap(name, func(req *http.Request) (httpx.Response, error) {
			in, err := prepare(req)
			if err != nil {
				return httpx.Response{}, err
			}
			result, err := handle(in)
			return success(result), err
		})
	}

	route := func(name string, handle endpoint) http.HandlerFunc {
		return adapt(name, handle, httpx.OK)
	}

	spec := []string{
		"name", "direction", "amount", "amount_mode", "frequency", "interval", "start_date", "account_id", "category",
	}
	create := command(func(q request, in application.RuleSpec) (application.Rule, error) {
		return service.Create(q.Context(), q.actor, q.meta, in)
	}, spec...)
	update := command(func(q request, in application.UpdateInput) (application.Rule, error) {
		return service.Update(q.Context(), q.actor, q.meta, q.id, in)
	}, append(spec, "expected_revision", "effective_from")...)
	change := func(action string) endpoint {
		return command(func(q request, in application.ChangeInput) (application.Rule, error) {
			return service.Change(q.Context(), q.actor, q.meta, q.id, action, in)
		}, "expected_revision", "effective_from")
	}
	r.Get("/recurrences", route("recurrences", list(service.Rules, false)))
	r.Get("/recurrences/{id}", route("recurrence", func(q request) (any, error) {
		return service.Rule(q.Context(), q.actor, q.id)
	}))
	r.Post("/recurrences", adapt("create_recurrence", create, httpx.Created))
	r.Put("/recurrences/{id}", route("update_recurrence", update))
	r.Delete("/recurrences/{id}", route("cancel_recurrence", change("CANCEL")))
	r.Post("/recurrences/{id}/pause", route("pause_recurrence", change("PAUSE")))
	r.Post("/recurrences/{id}/resume", route("resume_recurrence", change("RESUME")))

	match := command(func(q request, in application.MatchInput) (application.Occurrence, error) {
		return service.Match(q.Context(), q.actor, q.meta, q.id, in)
	}, "expected_revision", "operation_id")
	unmatch := command(func(q request, in revision) (application.Occurrence, error) {
		return service.Unmatch(q.Context(), q.actor, q.meta, q.id, q.operationID, in.Expected)
	}, "expected_revision")
	confirm := command(func(q request, in application.ConfirmInput) (application.Occurrence, error) {
		return service.Confirm(q.Context(), q.actor, q.meta, q.id, in)
	}, "expected_revision", "account_id", "business_date", "amount")
	skip := command(func(q request, in revision) (application.Occurrence, error) {
		return service.Skip(q.Context(), q.actor, q.meta, q.id, in.Expected)
	}, "expected_revision")
	const events = "/calendar/occurrences"
	const event = events + "/{id}"
	r.Get(events, route("occurrences", list(service.List, true)))
	r.Get(event, route("occurrence", func(q request) (any, error) {
		return service.Occurrence(q.Context(), q.actor, q.id)
	}))
	r.Post(event+"/matches", route("match_occurrence", match))
	r.Delete(event+"/matches/{operationID}", route("unmatch_occurrence", unmatch))
	r.Post(event+"/confirm", route("confirm_occurrence", confirm))
	r.Post(event+"/skip", route("skip_occurrence", skip))
}

func prepare(req *http.Request) (request, error) {
	ctx := req.Context()
	actor, ok := identityhttp.PrincipalFromContext(ctx)
	if !ok {
		return request{}, daily.ErrUnauthorized
	}
	id, operationID := chi.URLParam(req, "id"), chi.URLParam(req, "operationID")
	if (id != "" && !ledger.ValidID(id)) || (operationID != "" && !ledger.ValidID(operationID)) {
		return request{}, daily.ErrNotFound
	}
	write := req.Method != http.MethodGet
	if (write || id != "") && req.URL.RawQuery != "" {
		return request{}, httpx.ErrInvalidQuery
	}
	key, err := httpx.IdempotencyKey(req, write)
	if err != nil {
		return request{}, err
	}
	return request{
		Request: req, actor: actor, id: id, operationID: operationID,
		meta: daily.Metadata{Key: key, RequestID: httpx.RequestIDFromContext(ctx)},
	}, nil
}

func command[In, Out any](execute func(request, In) (Out, error), required ...string) endpoint {
	return func(q request) (any, error) {
		in, err := httpx.DecodeCommand[In](q.Request, required...)
		if err != nil {
			return nil, err
		}
		return execute(q, in)
	}
}
