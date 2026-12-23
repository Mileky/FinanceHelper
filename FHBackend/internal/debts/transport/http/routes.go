package debthttp

import (
	"context"

	"github.com/go-chi/chi/v5"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	financehttp "FinanceHelperBackend/internal/finance/transport/http"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/httpx"
)

type Service interface {
	FindPayments(context.Context, identity.Principal, debts.PaymentFilter) (daily.Page[debts.PaymentMatch], error)
	List(context.Context, identity.Principal, daily.Filter) (daily.Page[debts.View], error)
	Get(context.Context, identity.Principal, string) (debts.View, error)
	Schedule(context.Context, identity.Principal, string, daily.Filter) (daily.Page[debts.Version], error)
	Facts(context.Context, identity.Principal, string, daily.Filter) (daily.Page[debts.Fact], error)
	Balance(context.Context, identity.Principal, string, string) (debts.Balance, error)
	Dashboard(context.Context, identity.Principal, string) (debts.Dashboard, error)

	Create(context.Context, identity.Principal, daily.Metadata, debts.CreateInput) (debts.View, error)
	ChangeTerms(context.Context, identity.Principal, daily.Metadata, string, debts.TermsInput) (debts.View, error)
	PreviewReconciliation(context.Context, identity.Principal, string, debts.ReconcileInput) (debts.ReconciliationPreview, error)
	PreviewStatement(context.Context, identity.Principal, string, debts.StatementInput) (debts.StatementPreview, error)
	PreviewImport(context.Context, identity.Principal, string, debts.ImportInput) (debts.Version, error)
	Import(context.Context, identity.Principal, daily.Metadata, string, debts.ImportInput) (debts.View, error)
	Propose(context.Context, identity.Principal, string, debts.PaymentInput) (debts.Proposal, error)
	Pay(context.Context, identity.Principal, daily.Metadata, string, debts.PaymentInput) (debts.View, error)
	ReversePayment(context.Context, identity.Principal, daily.Metadata, string, string, debts.ReversePaymentInput) (debts.View, error)
	CorrectPayment(context.Context, identity.Principal, daily.Metadata, string, string, debts.CorrectPaymentInput) (debts.View, error)
	Reconcile(context.Context, identity.Principal, daily.Metadata, string, debts.ReconcileInput) (debts.View, error)
	Close(context.Context, identity.Principal, daily.Metadata, string, debts.RevisionInput) (debts.View, error)
	Statement(context.Context, identity.Principal, daily.Metadata, string, debts.StatementInput) (debts.View, error)
	Purchase(context.Context, identity.Principal, daily.Metadata, string, debts.PurchaseInput) (debts.View, error)
	Refund(context.Context, identity.Principal, daily.Metadata, string, debts.RefundInput) (debts.View, error)

	Simulate(context.Context, identity.Principal, debts.ScenarioInput) (debts.Scenario, error)
	SaveScenario(context.Context, identity.Principal, daily.Metadata, debts.ScenarioInput) (debts.Scenario, error)
	ListScenarios(context.Context, identity.Principal, daily.Filter) (daily.Page[debts.Scenario], error)
	GetScenario(context.Context, identity.Principal, string) (debts.Scenario, error)
	Compare(context.Context, identity.Principal, string, string) (debts.Comparison, error)
	AcceptScenario(context.Context, identity.Principal, daily.Metadata, string, debts.AcceptInput) (debts.Scenario, error)
}

type request = financehttp.BoundRequest
type endpoint = financehttp.Endpoint

type routes struct {
	router chi.Router
	financehttp.Binder
	service Service
}

const (
	debt      = "/debts/{id}"
	card      = "/credit-card-sources/{id}"
	scenarios = "/debt-scenarios"
)

func RegisterRoutes(r chi.Router, service Service, ew httpx.ErrorWriter) {
	h := routes{router: r, Binder: financehttp.NewBinder("debts", ew), service: service}
	h.reads()
	h.commands()
	h.scenarios()
}

func (h routes) get(path, name string, fn endpoint, required ...string) {
	h.router.Get(path, h.Read(name, func(q request) (any, error) {
		for _, field := range required {
			if !q.Query.Has(field) {
				return nil, httpx.ErrInvalidQuery
			}
		}
		return fn(q)
	}, required...))
}

func (h routes) list(path, name string, fn func(request, daily.Filter) (any, error)) {
	h.router.Get(path, h.Page(name, fn))
}

func (h routes) reads() {
	s := h.service
	h.router.Get("/debt-payments", h.Page("find_debt_payments", func(q request, f daily.Filter) (any, error) {
		input := debts.PaymentFilter{Filter: f, PaymentID: q.Query.Get("payment_id"), AccountID: q.Query.Get("account_id"), BusinessDate: q.Query.Get("business_date")}
		if input.PaymentID != "" {
			if q.Query.Has("amount") || input.AccountID != "" || input.BusinessDate != "" || f.Cursor != "" {
				return nil, httpx.ErrInvalidQuery
			}
		} else {
			if input.AccountID == "" || input.BusinessDate == "" || !q.Query.Has("amount") {
				return nil, httpx.ErrInvalidQuery
			}
			amount, err := money.Parse(q.Query.Get("amount"))
			if err != nil {
				return nil, httpx.QueryField("amount")
			}
			input.Amount = amount
		}
		return s.FindPayments(q.Context(), q.Actor, input)
	}, "payment_id", "account_id", "business_date", "amount"))
	h.list("/debts", "debts", func(q request, f daily.Filter) (any, error) {
		return s.List(q.Context(), q.Actor, f)
	})
	h.get(debt, "debt", func(q request) (any, error) {
		return s.Get(q.Context(), q.Actor, q.ID)
	})
	h.list(debt+"/schedule", "debt_schedule", func(q request, f daily.Filter) (any, error) {
		return s.Schedule(q.Context(), q.Actor, q.ID, f)
	})
	for path, kind := range map[string]string{"facts": "", "payments": "PAYMENT", "statements": "STATEMENT"} {
		h.list(debt+"/"+path, "debt_"+path, func(q request, f daily.Filter) (any, error) {
			f.Kind = kind
			return s.Facts(q.Context(), q.Actor, q.ID, f)
		})
	}
	h.get(debt+"/balance", "debt_balance", func(q request) (any, error) {
		return s.Balance(q.Context(), q.Actor, q.ID, q.Query.Get("as_of"))
	}, "as_of")
	h.get("/debts/dashboard", "debt_dashboard", func(q request) (any, error) {
		return s.Dashboard(q.Context(), q.Actor, q.Query.Get("month"))
	}, "month")
}
