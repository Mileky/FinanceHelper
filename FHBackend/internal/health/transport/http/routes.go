package healthhttp

import (
	"context"
	"errors"
	"net/http"
	"time"

	"github.com/go-chi/chi/v5"

	"FinanceHelperBackend/internal/platform/httpx"
)

type Pinger interface {
	Ping(context.Context) error
}

type status struct {
	Status string `json:"status"`
}

var errUnavailable = errors.New("database unavailable")

func MapError(err error) (httpx.APIError, bool) {
	if errors.Is(err, errUnavailable) {
		return httpx.APIError{
			Status: http.StatusServiceUnavailable, Code: "SERVICE_UNAVAILABLE",
			Message: "Сервис временно недоступен",
		}, true
	}
	return httpx.APIError{}, false
}

func RegisterRoutes(r chi.Router, db Pinger, ew httpx.ErrorWriter) {
	adapter := httpx.Adapter{Module: "health", Errors: ew}
	r.Get("/health/live", adapter.Wrap("live", func(*http.Request) (httpx.Response, error) {
		return httpx.OK(status{Status: "ok"}), nil
	}))
	r.Get("/health/ready", adapter.Wrap("ready", func(r *http.Request) (httpx.Response, error) {
		ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
		defer cancel()
		if err := db.Ping(ctx); err != nil || ctx.Err() != nil {
			return httpx.Response{}, errUnavailable
		}
		return httpx.OK(status{Status: "ok"}), nil
	}))
}
