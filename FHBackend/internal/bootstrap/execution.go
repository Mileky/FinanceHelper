package bootstrap

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"time"

	identityapp "FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/platform/httpx"
	"FinanceHelperBackend/internal/platform/postgres"
)

const (
	uploadBudget  = 60 * time.Second
	responseGrace = 5 * time.Second
)

func requestBudget(r *http.Request) time.Duration {
	path := r.URL.Path
	if path == "/health/live" || path == "/health/ready" {
		return 3 * time.Second
	}
	if r.Method == http.MethodPost && (path == "/api/v1/imports" || path == "/api/v1/imports/inspect") {
		return uploadBudget
	}
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		resource, _, _ := strings.Cut(strings.TrimPrefix(path, "/api/v1/"), "/")
		switch resource {
		case "accounts", "operations", "calendar", "recurrences", "budgets", "plans", "scenarios",
			"debts", "credit-card-sources", "debt-scenarios", "goals", "reserve", "fund-allocations", "transfers", "imports":
			return 15 * time.Second
		}
	}
	return 10 * time.Second
}

func withRequestBudget(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ctx, cancel := context.WithTimeout(r.Context(), requestBudget(r))
		defer cancel()
		deadline, _ := ctx.Deadline()
		ctrl := http.NewResponseController(w)
		_ = ctrl.SetReadDeadline(deadline)
		_ = ctrl.SetWriteDeadline(deadline.Add(responseGrace))
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

func executionError(err error) (httpx.APIError, bool) {
	if errors.Is(err, postgres.ErrCommitUnknown) || errors.Is(err, identityapp.ErrCommitUnknown) {
		return httpx.APIError{
			Status: http.StatusServiceUnavailable, Code: "COMMIT_OUTCOME_UNKNOWN",
			Message: "Результат сохранения неизвестен. Проверьте состояние. Повторяйте ту же команду только с прежним ключом идемпотентности",
		}, true
	}
	if postgres.IsTimeout(err) {
		return httpx.APIError{
			Status: http.StatusServiceUnavailable, Code: "REQUEST_TIMEOUT",
			Message: "Истекло время выполнения запроса",
		}, true
	}
	return httpx.APIError{}, false
}
