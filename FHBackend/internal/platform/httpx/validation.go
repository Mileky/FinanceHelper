package httpx

import (
	"net/http"

	"FinanceHelperBackend/internal/platform/validation"
)

var fieldMessages = map[validation.Reason]string{
	validation.Required:      "Обязательное поле",
	validation.Invalid:       "Проверьте значение поля",
	validation.InvalidDate:   "Укажите существующую дату в формате ГГГГ-ММ-ДД",
	validation.InvalidMonth:  "Укажите месяц в формате ГГГГ-ММ",
	validation.Positive:      "Значение должно быть больше нуля",
	validation.NonNegative:   "Значение должно быть не меньше нуля",
	validation.OutOfRange:    "Значение вне допустимого диапазона",
	validation.Mismatch:      "Значение не согласуется с другими полями",
	validation.Duplicate:     "Значение повторяется",
	validation.Unexpected:    "Уберите поле из запроса",
	validation.InvalidID:     "Укажите корректный идентификатор",
	validation.InvalidFormat: "Проверьте формат значения",
}

func withField(public APIError, err error) APIError {
	if public.Status != http.StatusUnprocessableEntity || public.Code != "VALIDATION_FAILED" || public.Details != nil {
		return public
	}
	path, reason, ok := validation.Details(err)
	message, known := fieldMessages[reason]
	if ok && known {
		public.Details = map[string]any{"fields": []FieldError{{Field: path, Code: string(reason), Message: message}}}
	}
	return public
}
