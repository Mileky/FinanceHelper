package notificationshttp

import (
	"errors"
	"net/http"

	app "FinanceHelperBackend/internal/notifications"
	"FinanceHelperBackend/internal/platform/httpx"
)

func MapError(err error) (httpx.APIError, bool) {
	switch {
	case errors.Is(err, app.ErrNotFound):
		return httpx.APIError{
			Status: http.StatusNotFound, Code: "NOT_FOUND", Message: "Ресурс не найден",
		}, true
	case errors.Is(err, app.ErrInvalid):
		return httpx.APIError{
			Status: http.StatusUnprocessableEntity, Code: "VALIDATION_FAILED", Message: "Проверьте значения полей",
		}, true
	case errors.Is(err, app.ErrConflict):
		return httpx.APIError{
			Status: http.StatusConflict, Code: "NOTIFICATION_CONFLICT", Message: "Обновите данные и повторите действие",
		}, true
	}
	return httpx.APIError{}, false
}
