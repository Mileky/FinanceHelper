package bootstrap

import (
	"log/slog"
	"net/http"

	"github.com/go-chi/chi/v5"

	analyticshttp "FinanceHelperBackend/internal/analytics/transport/http"
	calendarhttp "FinanceHelperBackend/internal/calendar/transport/http"
	debthttp "FinanceHelperBackend/internal/debts/transport/http"
	financehttp "FinanceHelperBackend/internal/finance/transport/http"
	healthhttp "FinanceHelperBackend/internal/health/transport/http"
	identityhttp "FinanceHelperBackend/internal/identity/transport/http"
	importshttp "FinanceHelperBackend/internal/imports/transport/http"
	notificationshttp "FinanceHelperBackend/internal/notifications/transport/http"
	planninghttp "FinanceHelperBackend/internal/planning/transport/http"
	"FinanceHelperBackend/internal/platform/httpx"
)

func NewHTTPHandler(logger *slog.Logger, db healthhttp.Pinger) http.Handler {
	return newHandler(logger, db, nil, nil)
}

func newHandler(logger *slog.Logger, db healthhttp.Pinger, auth *identityAPI, api *financialAPI, observers ...httpx.RequestObserver) http.Handler {
	ew := httpx.ErrorWriter{Mappers: []httpx.ErrorMapper{
		executionError, healthhttp.MapError, identityhttp.MapError, allocationError, importshttp.MapError, notificationshttp.MapError, financehttp.MapError,
	}}
	router := chi.NewRouter()
	router.Use(httpx.RequestID, httpx.Logging(logger, observers...), ew.Recovery, withRequestBudget)
	router.NotFound(func(w http.ResponseWriter, r *http.Request) {
		ew.Write(w, r, httpx.APIError{
			Status: http.StatusNotFound, Code: "NOT_FOUND", Message: "Ресурс не найден",
		})
	})
	router.MethodNotAllowed(func(w http.ResponseWriter, r *http.Request) {
		for _, method := range []string{"GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"} {
			if router.Match(chi.NewRouteContext(), method, r.URL.EscapedPath()) {
				w.Header().Add("Allow", method)
			}
		}
		ew.Write(w, r, httpx.APIError{
			Status: http.StatusMethodNotAllowed, Code: "METHOD_NOT_ALLOWED", Message: "Метод не поддерживается",
		})
	})
	healthhttp.RegisterRoutes(router, db, ew)
	if auth != nil {
		router.Route("/api/v1", func(r chi.Router) {
			identityhttp.RegisterRoutes(r, auth.service, auth.verifier, ew, auth.limit)
			r.Group(func(r chi.Router) {
				r.Use(identityhttp.RequireSession(auth.service, auth.verifier, ew))
				r.Use(confirmAllocations(ew))
				financehttp.RegisterRoutes(r, api.daily, ew)
				calendarhttp.RegisterRoutes(r, api.calendar, ew)
				planninghttp.RegisterRoutes(r, api.budgets, ew)
				planninghttp.RegisterPlanningRoutes(r, api.funds, api.plans, ew)
				planninghttp.RegisterForecastRoutes(r, api.plans, ew)
				debthttp.RegisterRoutes(r, api.debts, ew)
				importshttp.RegisterRoutes(r, api.imports, ew)
				analyticshttp.RegisterRoutes(r, api.analytics, ew)
				notificationshttp.RegisterRoutes(r, api.notifications, ew)
			})
		})
	}
	return router
}
