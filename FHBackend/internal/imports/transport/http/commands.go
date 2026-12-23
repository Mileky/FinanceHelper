package importshttp

import (
	"FinanceHelperBackend/internal/finance/application/daily"
	imports "FinanceHelperBackend/internal/imports/application"
	"FinanceHelperBackend/internal/platform/httpx"
	"FinanceHelperBackend/internal/platform/validation"
)

const maxDecisionBytes = 1 << 20

func (h routes) decide(q request) (any, error) {
	in, err := httpx.DecodeCommandLimit[imports.Decisions](q.Request, maxDecisionBytes,
		"expected_revision", "items", "items.number", "items.action",
		"items.refund_parts.allocation_id", "items.refund_parts.amount",
		"items.split.principal", "items.split.interest", "items.split.fees", "items.split.penalties")
	if err != nil {
		return nil, err
	}
	return h.service.Decide(q.Context(), q.Actor, q.Meta, q.ID, in)
}

func (h routes) approve(q request) (any, error) {
	var in imports.Confirmation
	fields, err := httpx.DecodeCommandFields(q.Request, &in, "expected_revision", "confirm")
	if err != nil {
		return nil, err
	}
	if fields["numbers"] {
		return nil, validation.Field(daily.ErrInvalid, "numbers", validation.Unexpected)
	}
	return h.service.Approve(q.Context(), q.Actor, q.Meta, q.ID, in)
}

func (h routes) cancel(q request) (any, error) {
	var in imports.Confirmation
	fields, err := httpx.DecodeCommandFields(q.Request, &in, "expected_revision", "confirm")
	if err != nil {
		return nil, err
	}
	if fields["numbers"] {
		return nil, validation.Field(daily.ErrInvalid, "numbers", validation.Unexpected)
	}
	if fields["confirm_rebase"] {
		return nil, validation.Field(daily.ErrInvalid, "confirm_rebase", validation.Unexpected)
	}
	if fields["preview_token"] {
		return nil, validation.Field(daily.ErrInvalid, "preview_token", validation.Unexpected)
	}
	return h.service.Cancel(q.Context(), q.Actor, q.Meta, q.ID, in)
}

func (h routes) retry(q request) (any, error) {
	in, err := httpx.DecodeCommand[imports.Confirmation](q.Request, "expected_revision", "confirm", "numbers")
	if err != nil {
		return nil, err
	}
	return h.service.Retry(q.Context(), q.Actor, q.Meta, q.ID, in)
}

func (h routes) saveTemplate(q request) (any, error) {
	required := []string{"name", "format", "options", "headers", "mapping", "mapping.date"}
	if q.ID != "" {
		required = append(required, "expected_revision")
	}
	in, err := httpx.DecodeCommand[imports.TemplateInput](q.Request, required...)
	if err != nil {
		return nil, err
	}
	return h.service.SaveTemplate(q.Context(), q.Actor, q.Meta, q.ID, in)
}

func (h routes) deleteTemplate(q request) (any, error) {
	in, err := httpx.DecodeCommand[imports.DeleteInput](q.Request, "expected_revision")
	if err != nil {
		return nil, err
	}
	return h.service.DeleteTemplate(q.Context(), q.Actor, q.Meta, q.ID, in)
}
