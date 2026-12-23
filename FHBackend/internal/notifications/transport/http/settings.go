package notificationshttp

import (
	"bytes"
	"encoding/json"
	"errors"
	"slices"

	app "FinanceHelperBackend/internal/notifications"
	"FinanceHelperBackend/internal/platform/httpx"
)

type settingsRequest struct {
	patch      app.Patch
	incomplete bool
}

func (in *settingsRequest) UnmarshalJSON(data []byte) error {
	if err := json.Unmarshal(data, &in.patch); err != nil {
		return err
	}
	fields, err := objectFields(data, "expected_revision", "channels", "lead_days")
	if err != nil || fields["channels"] == nil {
		return err
	}
	channels, err := objectFields(fields["channels"], "PAYMENTS", "BUDGET", "GOALS", "DEFICIT", "FORECAST")
	if err != nil {
		return err
	}
	for _, raw := range channels {
		flags, err := objectFields(raw, "in_app", "push")
		if err != nil {
			return err
		}
		if len(flags) != 2 {
			in.incomplete = true
		}
	}
	return nil
}

func objectFields(data []byte, allowed ...string) (map[string]json.RawMessage, error) {
	dec := json.NewDecoder(bytes.NewReader(data))
	if t, err := dec.Token(); err != nil || t != json.Delim('{') {
		return nil, errors.New("expected settings object")
	}
	fields := make(map[string]json.RawMessage)
	for dec.More() {
		t, err := dec.Token()
		k, ok := t.(string)
		if err != nil || !ok || !slices.Contains(allowed, k) || fields[k] != nil {
			return nil, errors.New("invalid or duplicate field")
		}
		var value json.RawMessage
		if err := dec.Decode(&value); err != nil || bytes.Equal(value, []byte("null")) {
			return nil, errors.New("invalid or null value")
		}
		fields[k] = value
	}
	_, err := dec.Token()
	return fields, err
}

func (in settingsRequest) Validate() []httpx.FieldError {
	p := in.patch
	if p.ExpectedRevision < 1 {
		return invalid("expected_revision", "Укажите текущую версию настроек")
	}
	if p.LeadDays != nil && (*p.LeadDays < 0 || *p.LeadDays > 365) {
		return invalid("lead_days", "Укажите число дней от 0 до 365")
	}
	if len(p.Channels) == 0 && (p.Channels != nil || p.LeadDays == nil) {
		return invalid("channels", "Укажите срок напоминания или хотя бы одну категорию")
	}
	if in.incomplete {
		return invalid("channels", "Для каждой категории укажите оба канала")
	}
	for _, c := range p.Channels {
		if c.Push && !c.InApp {
			return invalid("channels", "Для push включите уведомления в приложении")
		}
	}
	return nil
}

func invalid(field, message string) []httpx.FieldError {
	return []httpx.FieldError{{Field: field, Code: "INVALID", Message: message}}
}
