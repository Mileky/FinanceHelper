package financehttp

import (
	"errors"
	"net/http"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/platform/httpx"
)

func MapError(err error) (httpx.APIError, bool) {
	if conflict, ok := errors.AsType[*daily.AccountArchiveConflict](err); ok {
		return archiveError(conflict), true
	}
	switch {
	case errors.Is(err, daily.ErrUnauthorized):
		return httpx.APIError{
			Status: http.StatusUnauthorized, Code: "UNAUTHORIZED", Message: "Требуется авторизация",
		}, true
	case errors.Is(err, daily.ErrNotFound):
		return httpx.APIError{
			Status: http.StatusNotFound, Code: "NOT_FOUND", Message: "Ресурс не найден",
		}, true
	case errors.Is(err, daily.ErrBeforeOpening):
		return httpx.APIError{
			Status: http.StatusConflict, Code: "FINANCE_BEFORE_OPENING",
			Message: "Дата операции раньше даты начального остатка",
		}, true
	case errors.Is(err, daily.ErrArchived):
		return httpx.APIError{
			Status: http.StatusConflict, Code: "FINANCE_ARCHIVED",
			Message: "Архивная запись недоступна для новых операций",
		}, true
	case errors.Is(err, daily.ErrHasRefunds):
		return httpx.APIError{
			Status: http.StatusConflict, Code: "FINANCE_HAS_REFUNDS",
			Message: "Сначала отмените связанные возвраты",
		}, true
	case errors.Is(err, daily.ErrRefundLimit):
		return httpx.APIError{
			Status: http.StatusUnprocessableEntity, Code: "FINANCE_REFUND_LIMIT",
			Message: "Сумма возврата превышает невозвращённый остаток",
		}, true
	case errors.Is(err, daily.ErrConflict):
		return httpx.APIError{
			Status: http.StatusConflict, Code: "FINANCE_CONFLICT",
			Message: "Запрос противоречит текущему состоянию или предыдущей команде с тем же ключом",
		}, true
	case errors.Is(err, daily.ErrInvalid),
		errors.Is(err, money.ErrFormat), errors.Is(err, money.ErrRange):
		return httpx.APIError{
			Status: http.StatusUnprocessableEntity, Code: "VALIDATION_FAILED",
			Message: "Проверьте значения полей",
		}, true
	}
	return httpx.APIError{}, false
}

func archiveError(conflict *daily.AccountArchiveConflict) httpx.APIError {
	e := httpx.APIError{
		Status:  http.StatusConflict,
		Code:    "FINANCE_ARCHIVE_CONFIRMATION_REQUIRED",
		Details: map[string]any{"balance": conflict.Balance, "links": conflict.Links},
	}
	switch {
	case !conflict.Balance.IsZero():
		e.Code = "FINANCE_CONFLICT"
		e.Message = "Перед архивированием обнулите остаток на счёте"
	case len(conflict.Links) == 0:
		e.Message = "Активных связей больше нет. Повторите архивирование без подтверждения связей"
	default:
		e.Message = "У счёта есть активные связи. Переназначьте их или подтвердите архивирование. Связи сохранятся, новые операции по счёту будут недоступны"
		e.Details["links_version"] = conflict.LinksVersion
	}
	return e
}
