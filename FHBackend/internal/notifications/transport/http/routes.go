package notificationshttp

import (
	"context"
	"net/http"
	"net/url"
	"strconv"

	"github.com/go-chi/chi/v5"

	"FinanceHelperBackend/internal/finance/domain/ledger"
	identityapp "FinanceHelperBackend/internal/identity/application"
	identityhttp "FinanceHelperBackend/internal/identity/transport/http"
	app "FinanceHelperBackend/internal/notifications"
	"FinanceHelperBackend/internal/platform/httpx"
)

type Service interface {
	List(ctx context.Context, owner string, filter app.Filter) (app.Page, error)
	UnreadCount(ctx context.Context, owner string) (int64, error)
	Get(ctx context.Context, owner, id string) (app.Notification, error)
	MarkRead(ctx context.Context, owner, id string) (app.Notification, error)
	Settings(ctx context.Context, owner string) (app.Settings, error)
	UpdateSettings(ctx context.Context, owner string, patch app.Patch) (app.Settings, error)
	RegisterDevice(ctx context.Context, owner, platform, token string) (app.Device, error)
	RemoveDevice(ctx context.Context, owner, id string) error
}

type request struct {
	*http.Request
	owner, id string
	query     url.Values
}

type deviceRequest struct {
	Platform string `json:"platform"`
	Token    string `json:"token"`
}

type unreadResponse struct {
	Count int64 `json:"unread_count"`
}

func RegisterRoutes(r chi.Router, service Service, ew httpx.ErrorWriter) {
	adapter := httpx.Adapter{Module: "notifications", Errors: ew}
	route := func(name string, handle func(request) (httpx.Response, error), allowed ...string) http.HandlerFunc {
		return adapter.Wrap(name, func(req *http.Request) (httpx.Response, error) {
			actor, ok := identityhttp.PrincipalFromContext(req.Context())
			if !ok {
				return httpx.Response{}, identityapp.ErrUnauthorized
			}
			if _, err := httpx.IdempotencyKey(req, false); err != nil {
				return httpx.Response{}, err
			}
			q, err := httpx.QueryValues(req.URL.RawQuery, allowed...)
			if err != nil {
				return httpx.Response{}, err
			}
			id := chi.URLParam(req, "id")
			if id != "" && !ledger.ValidID(id) {
				return httpx.Response{}, app.ErrNotFound
			}
			if (req.Method == http.MethodGet || id != "") && req.ContentLength != 0 {
				return httpx.Response{}, httpx.APIError{
					Status: http.StatusBadRequest, Code: "INVALID_JSON", Message: "Для этого запроса тело не предусмотрено",
				}
			}
			return handle(request{Request: req, owner: actor.UserID, id: id, query: q})
		})
	}

	r.Get("/notifications", route("list", func(req request) (httpx.Response, error) {
		filter, err := listFilter(req.query)
		if err != nil {
			return httpx.Response{}, err
		}
		out, err := service.List(req.Context(), req.owner, filter)
		return httpx.OK(out), err
	}, "limit", "cursor", "unread_only"))
	r.Get("/notifications/unread-count", route("unread_count", func(req request) (httpx.Response, error) {
		n, err := service.UnreadCount(req.Context(), req.owner)
		return httpx.OK(unreadResponse{Count: n}), err
	}))
	r.Get("/notifications/{id}", route("get", func(req request) (httpx.Response, error) {
		out, err := service.Get(req.Context(), req.owner, req.id)
		return httpx.OK(out), err
	}))
	r.Post("/notifications/{id}/read", route("mark_read", func(req request) (httpx.Response, error) {
		out, err := service.MarkRead(req.Context(), req.owner, req.id)
		return httpx.OK(out), err
	}))
	r.Get("/notification-settings", route("settings", func(req request) (httpx.Response, error) {
		out, err := service.Settings(req.Context(), req.owner)
		return httpx.OK(out), err
	}))
	r.Patch("/notification-settings", route("update_settings", func(req request) (httpx.Response, error) {
		var in settingsRequest
		if err := httpx.DecodeJSON(req.Request, &in, 64<<10); err != nil {
			return httpx.Response{}, err
		}
		out, err := service.UpdateSettings(req.Context(), req.owner, in.patch)
		return httpx.OK(out), err
	}))
	r.Post("/push-devices", route("register_device", func(req request) (httpx.Response, error) {
		in, err := httpx.DecodeCommand[deviceRequest](req.Request, "platform", "token")
		if err != nil {
			return httpx.Response{}, err
		}
		if err := app.ValidateDevice(in.Platform, in.Token); err != nil {
			return httpx.Response{}, err
		}
		out, err := service.RegisterDevice(req.Context(), req.owner, in.Platform, in.Token)
		return httpx.OK(out), err
	}))
	r.Delete("/push-devices/{id}", route("remove_device", func(req request) (httpx.Response, error) {
		return httpx.NoContent(), service.RemoveDevice(req.Context(), req.owner, req.id)
	}))
}

func listFilter(q url.Values) (app.Filter, error) {
	limit, err := httpx.PageLimit(q)
	if err != nil || (q.Has("limit") && strconv.Itoa(limit) != q.Get("limit")) {
		return app.Filter{}, httpx.QueryField("limit")
	}
	if limit == 0 {
		limit = 50
	}
	unread := q.Get("unread_only")
	if unread != "" && unread != "false" && unread != "true" {
		return app.Filter{}, httpx.QueryField("unread_only")
	}
	if q.Has("cursor") && !ledger.ValidID(q.Get("cursor")) {
		return app.Filter{}, httpx.QueryField("cursor")
	}
	return app.Filter{Limit: limit, Cursor: q.Get("cursor"), UnreadOnly: unread == "true"}, nil
}
