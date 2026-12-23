package bootstrap

import (
	"encoding/json"
	"errors"
	"net/http"
	"regexp"

	"github.com/jackc/pgx/v5/pgconn"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/platform/httpx"
)

var confirmationToken = regexp.MustCompile(`^[0-9a-f]{64}$`)

func confirmAllocations(ew httpx.ErrorWriter) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			values := r.Header.Values("Allocation-Confirmation")
			if len(values) == 0 {
				next.ServeHTTP(w, r)
				return
			}
			if len(values) != 1 || !confirmationToken.MatchString(values[0]) {
				ew.Write(w, r, httpx.APIError{
					Status: http.StatusBadRequest, Code: "INVALID_ALLOCATION_CONFIRMATION",
					Message: "Проверьте подтверждение изменения остатка и накоплений",
				})
				return
			}
			ctx := daily.WithAllocationConfirmation(r.Context(), values[0])
			next.ServeHTTP(w, r.WithContext(ctx))
		})
	}
}

type reduction struct {
	AccountID    string      `json:"account_id"`
	AllocationID string      `json:"allocation_id"`
	GoalID       string      `json:"goal_id,omitempty"`
	BalanceAfter money.Money `json:"balance_after"`
	Before       money.Money `json:"before"`
	After        money.Money `json:"after"`
}

type negativeBalance struct {
	AccountID string      `json:"account_id"`
	Name      string      `json:"name"`
	Before    money.Money `json:"before"`
	Change    money.Money `json:"change"`
	After     money.Money `json:"after"`
}

type alternativeAccount struct {
	AccountID string      `json:"account_id"`
	Name      string      `json:"name"`
	Balance   money.Money `json:"balance"`
}

func allocationError(err error) (httpx.APIError, bool) {
	e, ok := errors.AsType[*pgconn.PgError](err)
	if ok && e.Code == "PFA02" {
		return httpx.APIError{
			Status: http.StatusConflict, Code: "BALANCE_REVIEW_CHANGED",
			Message: "Последствия изменились. Проверьте остаток и отправьте операцию без прежнего подтверждения",
		}, true
	}
	if !ok || e.Code != "PFA01" {
		return httpx.APIError{}, false
	}
	var preview struct {
		Token      string               `json:"confirmation_token"`
		Reductions []reduction          `json:"reductions"`
		Negative   []negativeBalance    `json:"negative_balances"`
		Accounts   []alternativeAccount `json:"alternative_accounts"`
	}
	if json.Unmarshal([]byte(e.Detail), &preview) != nil ||
		!confirmationToken.MatchString(preview.Token) || len(preview.Reductions)+len(preview.Negative) == 0 {
		return httpx.APIError{}, false
	}
	details := map[string]any{"confirmation_token": preview.Token}
	code, message := "ALLOCATION_CONFIRMATION_REQUIRED", "Подтвердите уменьшение сумм, отложенных на цели или резерв"
	if len(preview.Reductions) > 0 {
		details["reductions"] = preview.Reductions
	}
	if len(preview.Negative) > 0 {
		details["negative_balances"] = preview.Negative
		if len(preview.Accounts) > 0 {
			details["alternative_accounts"] = preview.Accounts
		}
		if len(preview.Reductions) == 0 {
			code, message = "NEGATIVE_BALANCE_CONFIRMATION_REQUIRED", "После операции остаток на счёте будет отрицательным. Подтвердите изменение остатка"
		} else {
			message = "Подтвердите отрицательный остаток и уменьшение накоплений"
		}
	}
	return httpx.APIError{
		Status: http.StatusConflict, Code: code, Message: message, Details: details,
	}, true
}
