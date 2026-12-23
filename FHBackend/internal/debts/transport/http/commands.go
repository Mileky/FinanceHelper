package debthttp

import (
	"context"
	"net/http"

	"github.com/go-chi/chi/v5"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/httpx"
	"FinanceHelperBackend/internal/platform/validation"
)

const maxScheduleBytes = 1 << 20

func (h routes) post(path, name string, handle endpoint) {
	h.router.Post(path, h.Update(name, handle))
}

func (h routes) preview(path, name string, handle endpoint) {
	h.router.Post(path, h.Read(name, handle))
}

func change[T, R any](run func(context.Context, identity.Principal, daily.Metadata, string, T) (R, error), fields ...string) endpoint {
	return func(q request) (any, error) {
		in, err := httpx.DecodeCommand[T](q.Request, fields...)
		if err != nil {
			return nil, err
		}
		return run(q.Context(), q.Actor, q.Meta, q.ID, in)
	}
}

func paymentChange[T any](run func(context.Context, identity.Principal, daily.Metadata, string, string, T) (debts.View, error), fields ...string) endpoint {
	return func(q request) (any, error) {
		id := chi.URLParam(q.Request, "payment_id")
		if !ledger.ValidID(id) {
			return nil, daily.ErrNotFound
		}
		in, err := httpx.DecodeCommand[T](q.Request, fields...)
		if err != nil {
			return nil, err
		}
		return run(q.Context(), q.Actor, q.Meta, q.ID, id, in)
	}
}

func decodeSchedule(r *http.Request, apply bool) (debts.ImportInput, error) {
	fields := []string{
		"expected_revision", "effective_from", "source", "source_date", "reference", "items",
		"items.due_date", "items.amount", "items.split.principal", "items.split.interest", "items.split.fees", "items.split.penalties",
	}
	if apply {
		fields = append(fields, "confirm")
	}
	in, err := httpx.DecodeCommandLimit[debts.ImportInput](r, maxScheduleBytes, fields...)
	if err != nil {
		return debts.ImportInput{}, err
	}
	if in.Confirm != apply {
		return debts.ImportInput{}, validation.Field(daily.ErrInvalid, "confirm", validation.Invalid)
	}
	return in, nil
}

func (h routes) commands() {
	s := h.service
	h.router.Post("/debts", h.Create("create_debt", func(q request) (any, error) {
		in, err := httpx.DecodeCommand[debts.CreateInput](q.Request,
			"kind", "name", "creditor", "opening_date", "opening_balance", "opening_source", "terms",
			"terms.rate_changes.effective_from", "terms.rate_changes.annual_rate")
		if err != nil {
			return nil, err
		}
		return s.Create(q.Context(), q.Actor, q.Meta, in)
	}))
	h.post(debt+"/terms", "debt_terms", change(s.ChangeTerms,
		"expected_revision", "effective_from", "terms", "terms.rate_changes.effective_from", "terms.rate_changes.annual_rate"))
	h.preview(debt+"/schedule-import/preview", "preview_debt_schedule", func(q request) (any, error) {
		in, err := decodeSchedule(q.Request, false)
		if err != nil {
			return nil, err
		}
		return s.PreviewImport(q.Context(), q.Actor, q.ID, in)
	})
	h.post(debt+"/schedule-import", "import_debt_schedule", func(q request) (any, error) {
		in, err := decodeSchedule(q.Request, true)
		if err != nil {
			return nil, err
		}
		return s.Import(q.Context(), q.Actor, q.Meta, q.ID, in)
	})
	payment := []string{"expected_revision", "business_date", "amount", "split.principal", "split.interest", "split.fees", "split.penalties"}
	h.preview(debt+"/payment-proposal", "propose_debt_payment", func(q request) (any, error) {
		in, err := httpx.DecodeCommand[debts.PaymentInput](q.Request, payment...)
		if err != nil {
			return nil, err
		}
		return s.Propose(q.Context(), q.Actor, q.ID, in)
	})
	h.post(debt+"/payments", "pay_debt", change(s.Pay, append(payment, "account_id", "split", "source")...))
	h.post(debt+"/payments/{payment_id}/reverse", "reverse_debt_payment",
		paymentChange(s.ReversePayment, "expected_revision", "reason", "confirm"))
	h.post(debt+"/payments/{payment_id}/correct", "correct_debt_payment",
		paymentChange(s.CorrectPayment, append(payment, "account_id", "split", "source", "reason", "confirm")...))
	h.preview(debt+"/reconciliations/preview", "preview_reconciliation", func(q request) (any, error) {
		in, err := httpx.DecodeCommand[debts.ReconcileInput](q.Request, "expected_revision", "business_date", "confirmed_balance", "reference")
		if err != nil {
			return nil, err
		}
		return s.PreviewReconciliation(q.Context(), q.Actor, q.ID, in)
	})
	h.post(debt+"/reconciliations", "reconcile_debt", change(s.Reconcile,
		"expected_revision", "business_date", "confirmed_balance", "reference"))
	h.post(debt+"/close", "close_debt", change(s.Close, "expected_revision"))
	h.preview(debt+"/statements/preview", "preview_card_statement", func(q request) (any, error) {
		in, err := httpx.DecodeCommand[debts.StatementInput](q.Request, "expected_revision", "business_date", "reference", "statement")
		if err != nil {
			return nil, err
		}
		return s.PreviewStatement(q.Context(), q.Actor, q.ID, in)
	})
	h.post(debt+"/statements", "card_statement", change(s.Statement,
		"expected_revision", "business_date", "reference", "statement"))
	h.post(card+"/purchases", "card_purchase", change(s.Purchase,
		"expected_revision", "business_date", "amount", "allocations.category", "allocations.amount"))
	h.post(card+"/refunds", "card_refund", change(s.Refund,
		"expected_revision", "business_date", "amount", "purchase_id", "allocations.allocation_id", "allocations.amount"))
}

func (h routes) scenarios() {
	s := h.service
	required := []string{"debt_ids", "parameters", "parameters.as_of", "parameters.months"}
	h.preview("/debts/simulate", "simulate_debts", func(q request) (any, error) {
		in, err := httpx.DecodeCommand[debts.ScenarioInput](q.Request, required...)
		if err != nil {
			return nil, err
		}
		return s.Simulate(q.Context(), q.Actor, in)
	})
	saveFields := append(required, "name")
	h.router.Post(scenarios, h.Create("save_debt_scenario", func(q request) (any, error) {
		in, err := httpx.DecodeCommand[debts.ScenarioInput](q.Request, saveFields...)
		if err != nil {
			return nil, err
		}
		return s.SaveScenario(q.Context(), q.Actor, q.Meta, in)
	}))
	h.list(scenarios, "debt_scenarios", func(q request, f daily.Filter) (any, error) {
		return s.ListScenarios(q.Context(), q.Actor, f)
	})
	h.get(scenarios+"/{id}", "debt_scenario", func(q request) (any, error) {
		return s.GetScenario(q.Context(), q.Actor, q.ID)
	})
	h.get(scenarios+"/compare", "compare_debt_scenarios", func(q request) (any, error) {
		return s.Compare(q.Context(), q.Actor, q.Query.Get("left"), q.Query.Get("right"))
	}, "left", "right")
	h.router.Post(scenarios+"/{id}/accept", h.Create("accept_debt_scenario",
		change(s.AcceptScenario, "strategy", "confirm")))
}
