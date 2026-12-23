package importshttp

import (
	"errors"
	"net/http"

	imports "FinanceHelperBackend/internal/imports/application"
	"FinanceHelperBackend/internal/imports/domain/statement"
	"FinanceHelperBackend/internal/platform/httpx"
)

func MapError(err error) (httpx.APIError, bool) {
	if changed, ok := errors.AsType[*imports.ChangedPreview](err); ok {
		return httpx.APIError{Status: http.StatusConflict, Code: "IMPORT_PREVIEW_CHANGED",
			Message: "Последствия импорта изменились. Проверьте обновлённый расчёт и подтвердите снова.",
			Details: map[string]any{"preview": changed.Preview}}, true
	}
	switch {
	case errors.Is(err, statement.ErrLimit):
		return httpx.APIError{Status: http.StatusRequestEntityTooLarge, Code: "IMPORT_LIMIT", Message: "Превышен размер файла или лимит данных выписки"}, true
	case errors.Is(err, statement.ErrFormat):
		reason, row, column := statement.FormatDetails(err)
		details := map[string]any{"reason": reason}
		if row > 0 {
			details["row"] = row
		}
		if column > 0 {
			details["column"] = column
		}
		return httpx.APIError{
			Status: http.StatusUnprocessableEntity, Code: "IMPORT_INVALID_FILE",
			Message: "Загрузите корректный файл CSV или XLSX", Details: details,
		}, true
	case errors.Is(err, statement.ErrMapping):
		return httpx.APIError{Status: http.StatusUnprocessableEntity, Code: "IMPORT_INVALID_MAPPING", Message: "Проверьте параметры чтения и соответствие столбцов"}, true
	case errors.Is(err, imports.ErrRateLimit):
		return httpx.APIError{Status: http.StatusTooManyRequests, Code: "IMPORT_RATE_LIMIT", Message: "Лимит импорта исчерпан. Повторите попытку позже"}, true
	default:
		return httpx.APIError{}, false
	}
}
