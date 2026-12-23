package financehttp

import (
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/platform/httpx"
	"FinanceHelperBackend/internal/platform/validation"
)

func (h handlers) createOperation(r request) (httpx.Response, error) {
	var in daily.OperationInput
	fields, err := httpx.DecodeCommandFields(r.Request, &in, "kind", "account_id", "business_date", "amount")
	if err != nil {
		return httpx.Response{}, err
	}
	if fields["target_account_id"] {
		return httpx.Response{}, validation.Field(daily.ErrInvalid, "target_account_id", validation.Unexpected)
	}
	if in.Kind != daily.Income && in.Kind != daily.Expense {
		return httpx.Response{}, validation.Field(daily.ErrInvalid, "kind", validation.Invalid)
	}
	return h.post(r, in)
}

type transferRequest struct {
	AccountID       string      `json:"account_id"`
	TargetAccountID string      `json:"target_account_id"`
	BusinessDate    string      `json:"business_date"`
	Amount          money.Money `json:"amount"`
	Description     string      `json:"description"`
}

func (h handlers) transfer(r request) (httpx.Response, error) {
	required := []string{"account_id", "target_account_id", "business_date", "amount"}
	in, err := httpx.DecodeCommand[transferRequest](r.Request, required...)
	if err != nil {
		return httpx.Response{}, err
	}
	return h.post(r, daily.OperationInput{
		Kind: daily.Transfer, AccountID: in.AccountID, TargetAccountID: in.TargetAccountID,
		BusinessDate: in.BusinessDate, Amount: in.Amount, Description: in.Description,
	})
}

func (h handlers) post(r request, in daily.OperationInput) (httpx.Response, error) {
	operation, err := h.service.CreateOperation(
		r.Context(),
		r.actor,
		r.meta,
		in,
	)
	return httpx.Created(operation), err
}

func (h handlers) getTransfer(r request) (httpx.Response, error) {
	operation, err := h.service.GetOperation(r.Context(), r.actor, r.id)
	if err != nil {
		return httpx.Response{}, err
	}
	if operation.Kind != daily.Transfer {
		return httpx.Response{}, daily.ErrNotFound
	}
	return httpx.OK(operation), nil
}

func (h handlers) refund(r request) (httpx.Response, error) {
	required := []string{"account_id", "business_date", "amount"}
	in, err := httpx.DecodeCommand[daily.RefundInput](r.Request, required...)
	if err != nil {
		return httpx.Response{}, err
	}
	operation, err := h.service.Refund(
		r.Context(),
		r.actor,
		r.meta,
		r.id,
		in,
	)
	return httpx.Created(operation), err
}

func (h handlers) suggest(r request) (httpx.Response, error) {
	in, err := httpx.DecodeCommand[daily.SuggestionInput](r.Request, "kind")
	if err != nil {
		return httpx.Response{}, err
	}
	suggestion, err := h.service.SuggestCategory(r.Context(), r.actor, in)
	return httpx.OK(suggestion), err
}
