package financehttp

import (
	"net/http"
	"net/url"

	"github.com/go-chi/chi/v5"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/httpx"
)

type BoundRequest struct {
	*http.Request
	Actor identity.Principal
	Meta  daily.Metadata
	ID    string
	Month string
	Query url.Values
}

type Endpoint func(BoundRequest) (any, error)

type Binder struct {
	adapter httpx.Adapter
}

func NewBinder(module string, errors httpx.ErrorWriter) Binder {
	return Binder{adapter: httpx.Adapter{Module: module, Errors: errors}}
}

func (b Binder) bind(name string, status int, write bool, handle Endpoint, filters ...string) http.HandlerFunc {
	run := func(r request) (httpx.Response, error) {
		query, err := httpx.QueryValues(r.URL.RawQuery, filters...)
		if err != nil {
			return httpx.Response{}, err
		}
		body, err := handle(BoundRequest{
			Request: r.Request, Actor: r.actor, Meta: r.meta, ID: r.id,
			Month: chi.URLParam(r.Request, "month"), Query: query,
		})
		return httpx.Response{Status: status, Body: body}, err
	}
	if write {
		run = keyed(run)
	}
	return b.adapter.Wrap(name, authenticated(run))
}

func (b Binder) Read(name string, handle Endpoint, filters ...string) http.HandlerFunc {
	return b.bind(name, http.StatusOK, false, handle, filters...)
}

func (b Binder) Update(name string, handle Endpoint) http.HandlerFunc {
	return b.bind(name, http.StatusOK, true, handle)
}

func (b Binder) Create(name string, handle Endpoint) http.HandlerFunc {
	return b.bind(name, http.StatusCreated, true, handle)
}

func (b Binder) Accept(name string, handle Endpoint) http.HandlerFunc {
	return b.bind(name, http.StatusAccepted, true, handle)
}

func (b Binder) Page(name string, list func(BoundRequest, daily.Filter) (any, error), filters ...string) http.HandlerFunc {
	return b.Read(name, func(q BoundRequest) (any, error) {
		f, err := pageFilter(q.Query)
		if err != nil {
			return nil, err
		}
		return list(q, f)
	}, append([]string{"limit", "cursor"}, filters...)...)
}
