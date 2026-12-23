package identityhttp

import (
	"errors"
	"net/http"

	"FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/platform/httpx"
)

func MapError(err error) (httpx.APIError, bool) {
	switch {
	case errors.Is(err, application.ErrInvalidInput):
		return httpx.APIError{
			Status: http.StatusUnprocessableEntity, Code: "VALIDATION_FAILED",
			Message: "Проверьте значения полей",
		}, true
	case errors.Is(err, application.ErrInvalidToken):
		return httpx.APIError{
			Status: http.StatusBadRequest, Code: "INVALID_TOKEN",
			Message: "Одноразовый код недействителен или истёк",
		}, true
	case errors.Is(err, application.ErrCredentials):
		return httpx.APIError{
			Status: http.StatusUnauthorized, Code: "INVALID_CREDENTIALS",
			Message: "Неверные учётные данные",
		}, true
	case errors.Is(err, application.ErrUnauthorized):
		return httpx.APIError{
			Status: http.StatusUnauthorized, Code: "UNAUTHORIZED",
			Message: "Требуется авторизация",
		}, true
	case errors.Is(err, application.ErrNotFound):
		return httpx.APIError{
			Status: http.StatusNotFound, Code: "NOT_FOUND",
			Message: "Ресурс не найден",
		}, true
	case errors.Is(err, application.ErrConflict):
		return httpx.APIError{
			Status: http.StatusConflict, Code: "PROFILE_REVISION_CONFLICT",
			Message: "Профиль изменился. Обновите данные и повторите действие",
		}, true
	case errors.Is(err, application.ErrUnavailable):
		return httpx.APIError{
			Status: http.StatusServiceUnavailable, Code: "SERVICE_UNAVAILABLE",
			Message: "Сервис временно недоступен",
		}, true
	case errors.Is(err, application.ErrBusy):
		return httpx.APIError{
			Status: http.StatusTooManyRequests, Code: "TOO_MANY_REQUESTS",
			Message: "Слишком много запросов. Попробуйте позже",
		}, true
	}
	return httpx.APIError{}, false
}
