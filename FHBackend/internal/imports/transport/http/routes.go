package importshttp

import (
	"context"
	"strconv"

	"github.com/go-chi/chi/v5"

	"FinanceHelperBackend/internal/finance/application/daily"
	financehttp "FinanceHelperBackend/internal/finance/transport/http"
	"FinanceHelperBackend/internal/identity"
	imports "FinanceHelperBackend/internal/imports/application"
	"FinanceHelperBackend/internal/imports/domain/statement"
	"FinanceHelperBackend/internal/platform/httpx"
	"FinanceHelperBackend/internal/platform/validation"
)

type Service interface {
	Inspect(context.Context, identity.Principal, string, []byte, statement.Options) (imports.Inspection, error)
	Upload(context.Context, identity.Principal, daily.Metadata, string, []byte, imports.UploadInput) (imports.Batch, error)
	Batches(context.Context, identity.Principal, daily.Filter) (daily.Page[imports.Batch], error)
	Batch(context.Context, identity.Principal, string) (imports.Batch, error)
	Rows(context.Context, identity.Principal, string, daily.Filter, int) (daily.Page[imports.Row], error)
	Decide(context.Context, identity.Principal, daily.Metadata, string, imports.Decisions) (imports.Batch, error)
	Approve(context.Context, identity.Principal, daily.Metadata, string, imports.Confirmation) (imports.Batch, error)
	Retry(context.Context, identity.Principal, daily.Metadata, string, imports.Confirmation) (imports.Batch, error)
	Cancel(context.Context, identity.Principal, daily.Metadata, string, imports.Confirmation) (imports.Batch, error)

	Templates(context.Context, identity.Principal, daily.Filter) (daily.Page[imports.Template], error)
	Template(context.Context, identity.Principal, string) (imports.Template, error)
	SaveTemplate(context.Context, identity.Principal, daily.Metadata, string, imports.TemplateInput) (imports.Template, error)
	DeleteTemplate(context.Context, identity.Principal, daily.Metadata, string, imports.DeleteInput) (imports.Template, error)
}

type request = financehttp.BoundRequest
type endpoint = financehttp.Endpoint

type routes struct {
	financehttp.Binder
	service Service
	uploads chan struct{}
}

func RegisterRoutes(r chi.Router, service Service, ew httpx.ErrorWriter) {
	h := routes{
		Binder:  financehttp.NewBinder("imports", ew),
		service: service, uploads: make(chan struct{}, maxConcurrentUploads),
	}
	r.Post("/imports/inspect", h.Read("inspect_statement", h.limited(h.inspect)))
	r.Post("/imports", h.Create("upload_statement", h.limited(h.upload)))
	r.Get("/imports", h.Page("list_imports", func(q request, f daily.Filter) (any, error) {
		return service.Batches(q.Context(), q.Actor, f)
	}))
	const batch = "/imports/{id}"
	r.Get(batch, h.Read("get_import", func(q request) (any, error) {
		return service.Batch(q.Context(), q.Actor, q.ID)
	}))
	r.Get(batch+"/rows", h.Page("list_import_rows", func(q request, f daily.Filter) (any, error) {
		f.Kind = q.Query.Get("status")
		line := 0
		if q.Query.Has("transfer_for") {
			n, err := strconv.Atoi(q.Query.Get("transfer_for"))
			if err != nil || n < 1 || n > 1<<31-1 {
				return nil, httpx.ErrInvalidQuery
			}
			line = n
		}
		return service.Rows(q.Context(), q.Actor, q.ID, f, line)
	}, "status", "transfer_for"))
	r.Post(batch+"/decisions", h.Update("decide_import", h.decide))
	r.Post(batch+"/approve", h.Accept("approve_import", h.approve))
	r.Post(batch+"/cancel", h.Update("cancel_import", h.cancel))
	r.Post(batch+"/retry", h.Accept("retry_import", h.retry))

	const template = "/import-templates/{id}"
	r.Get("/import-templates", h.Page("list_import_templates", func(q request, f daily.Filter) (any, error) {
		return service.Templates(q.Context(), q.Actor, f)
	}))
	r.Post("/import-templates", h.Create("create_import_template", h.saveTemplate))
	r.Get(template, h.Read("get_import_template", func(q request) (any, error) {
		return service.Template(q.Context(), q.Actor, q.ID)
	}))
	r.Put(template, h.Update("update_import_template", h.saveTemplate))
	r.Post(template+"/delete", h.Update("delete_import_template", h.deleteTemplate))
}

func (h routes) limited(handle endpoint) endpoint {
	return func(q request) (any, error) {
		select {
		case h.uploads <- struct{}{}:
			defer func() { <-h.uploads }()
			return handle(q)
		default:
			return nil, imports.ErrRateLimit
		}
	}
}

func (h routes) inspect(q request) (any, error) {
	in, err := readUpload[statement.Options](q.Request, false)
	if err != nil {
		return nil, err
	}
	return h.service.Inspect(q.Context(), q.Actor, in.filename, in.data, in.options)
}

func (h routes) upload(q request) (any, error) {
	in, err := readUpload[imports.UploadInput](q.Request, true, "mapping.date", "accounts.label")
	if err != nil {
		return nil, err
	}
	for i, source := range in.options.Accounts {
		if (source.AccountID == "") == (source.CardID == "") {
			return nil, validation.Field(daily.ErrInvalid, validation.Index("accounts", i)+".account_id", validation.Mismatch)
		}
	}
	return h.service.Upload(q.Context(), q.Actor, q.Meta, in.filename, in.data, in.options)
}
