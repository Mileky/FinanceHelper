package plans

import (
	"cmp"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"log/slog"
	"time"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/identity"
	identityapp "FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/intelligence/forecast"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

type expenseRequest struct {
	input forecast.Input
	zone  string
}

type expensePrediction struct {
	Version, Artifact string
	Forecasts         []forecast.Estimate
	RefundFloor       bool
	LocalMonths       []string `json:",omitempty"`
	sparse            bool
	zone, date        string
	ledger            int64
}

func (u session) prepareExpense(ctx context.Context) (expenseRequest, error) {
	in, err := u.ports.Expenses.Prepare(ctx, u.Owner, u.Today)
	return expenseRequest{input: in, zone: u.BusinessTimezone()}, err
}

func (s *Service) predict(ctx context.Context, p identity.Principal) *expensePrediction {
	if s.predictor == nil {
		return nil
	}
	req, err := within(ctx, s, p, func(ctx context.Context, u session) (expenseRequest, error) {
		return u.prepareExpense(ctx)
	})
	if err != nil {
		return nil
	}
	return s.infer(ctx, req)
}

func (s *Service) infer(ctx context.Context, req expenseRequest) *expensePrediction {
	in := req.input
	call, cancel := context.WithTimeout(ctx, 1500*time.Millisecond)
	defer cancel()
	out, err := s.predictor.Predict(call, in.Request, in.Artifact)
	if err != nil || call.Err() != nil || out.Validate(in.Request, in.Artifact) != nil {
		slog.WarnContext(ctx, "expense inference unavailable, using local forecast")
		return nil
	}
	if out.Status != "SUCCESS" {
		return nil
	}
	return &expensePrediction{Version: out.Version, Artifact: out.Artifact, Forecasts: out.Forecasts,
		sparse:      sparsePurchases(in.Request.Date, in.Request.History),
		RefundFloor: *out.RefundFloor, zone: req.zone, date: out.Date, ledger: in.Ledger}
}

func (u session) outlook(ctx context.Context, persist bool, prediction *expensePrediction) (Outlook, error) {
	snap, err := u.snapshot(ctx, PlanInput{Options: plancalc.Options{Horizon: 3}})
	if err != nil {
		return Outlook{}, err
	}
	start, err := time.Parse(monthFormat, u.Today[:7])
	if err != nil {
		return Outlook{}, err
	}
	flows, err := u.ports.Store.CashFlows(ctx, u.Owner, start.AddDate(0, -3, 0).Format(time.DateOnly), u.Today)
	if err != nil {
		return Outlook{}, err
	}
	data := snap.Input
	data.Months, err = plancalc.MandatoryMonths(data)
	if err != nil {
		return Outlook{}, err
	}
	data.Months = data.Months[:min(2, len(data.Months))]
	data.Goals = nil
	data.Debts = nil
	basis := struct {
		Version, Zone string
		Ledger        int64
		History       []Flow
		Data          plancalc.Input
		InputBasis    string               `json:",omitempty"`
		Prediction    *expensePrediction   `json:",omitempty"`
		LocalBounds   *[2]*ExpenseInterval `json:",omitempty"`
	}{Version: outlookMethod, Zone: u.BusinessTimezone(), Ledger: snap.LedgerSequence, History: flows, Data: data}
	inputs, err := json.Marshal(basis)
	if err != nil {
		return Outlook{}, err
	}
	sum := sha256.Sum256(inputs)
	inputBasis := hex.EncodeToString(sum[:])
	var run Outlook
	if prediction != nil && prediction.zone == basis.Zone && prediction.date == u.Today &&
		prediction.ledger == basis.Ledger && u.ports.Expenses.Active(ctx, prediction.Version, prediction.Artifact) {
		run, err = calculateOutlook(data, flows, u.At, prediction.Forecasts)
		if err == nil {
			decision := *prediction
			if prediction.sparse {
				run, decision.LocalMonths = selectSparse(data, flows, run, prediction.Forecasts)
			}
			basis.Version, basis.InputBasis, basis.Prediction = run.Method, inputBasis, &decision
		} else {
			slog.WarnContext(ctx, "inconsistent expense forecast, using local forecast")
			run = Outlook{}
		}
	}
	if run.Method == "" {
		run, err = makeOutlook(data, flows, u.At)
		if err != nil {
			return Outlook{}, err
		}
	}
	var localMonths []string
	if basis.Prediction != nil {
		localMonths = basis.Prediction.LocalMonths
	}
	before := [2]*ExpenseInterval{run.Months[0].ExpenseInterval, run.Months[1].ExpenseInterval}
	AddLocalIntervals(run, localMonths)
	after := [2]*ExpenseInterval{run.Months[0].ExpenseInterval, run.Months[1].ExpenseInterval}
	if before != after {
		basis.LocalBounds, basis.InputBasis = &after, inputBasis
	}
	if basis.InputBasis != "" {
		inputs, err = json.Marshal(basis)
		if err != nil {
			return Outlook{}, err
		}
		sum = sha256.Sum256(inputs)
	}
	run.InputBasis = basis.InputBasis
	run.Basis = hex.EncodeToString(sum[:])
	if !persist {
		return run, nil
	}
	return u.ports.Outlooks.SaveOutlook(ctx, u.Owner, run, inputs)
}

func (s *Service) Outlook(ctx context.Context, p identity.Principal) (Outlook, error) {
	prediction := s.predict(ctx, p)
	return within(ctx, s, p, func(ctx context.Context, u session) (Outlook, error) { return u.outlook(ctx, false, prediction) })
}
func (s *Service) RecordOutlook(ctx context.Context, p identity.Principal, meta daily.Metadata) (Outlook, error) {
	prediction := s.predict(ctx, p)
	return mutate(ctx, s, p, meta, "outlook", "", struct{}{}, func(ctx context.Context, u session) (Outlook, error) {
		return u.outlook(ctx, true, prediction)
	})
}

func (s *Service) OutlookHistory(ctx context.Context, p identity.Principal, f daily.Filter) (daily.Page[Outlook], error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (daily.Page[Outlook], error) {
		rows, err := u.ports.Outlooks.Outlooks(ctx, u.Owner, f)
		if err != nil {
			return daily.Page[Outlook]{}, err
		}
		out, err := page(rows, f, func(v Outlook) string { return v.ID })
		if err != nil || len(out.Items) == 0 {
			return out, err
		}
		fresh, err := u.outlook(ctx, false, nil)
		if err != nil {
			return out, err
		}
		from := u.Today[:7]
		for i := range out.Items {
			v := &out.Items[i]
			v.Stale = cmp.Or(v.InputBasis, v.Basis) != cmp.Or(fresh.InputBasis, fresh.Basis)
			from = min(from, v.AsOf[:7])
		}
		if from == u.Today[:7] {
			return out, nil
		}
		flows, err := u.ports.Store.CashFlows(ctx, u.Owner, from+"-01", u.Today)
		if err != nil {
			return out, err
		}
		for _, v := range out.Items {
			for i := range v.Months {
				m := &v.Months[i]
				if m.Month >= u.Today[:7] {
					continue
				}
				facts, err := aggregate(flows, func(month string) bool { return month == m.Month })
				if err != nil {
					return out, err
				}
				m.Actual = &ComparisonActual{Income: facts.income, Expenses: facts.expenses}
			}
		}
		return out, nil
	})
}

func (s *Service) scheduled(ctx context.Context, owner string, fn func(context.Context, session) error) error {
	_, err := s.work.WithinIdempotent(ctx, func(ctx context.Context, ports Ports) (struct{}, error) {
		if err := ports.Store.LockOwner(ctx, owner); err != nil {
			return struct{}{}, err
		}
		zone, at, err := ports.Outlooks.OutlookClock(ctx, owner)
		if err != nil || at.IsZero() {
			return struct{}{}, err
		}
		if zone == "" {
			zone = "UTC"
		}
		today, err := (identityapp.User{Timezone: zone}).LocalDate(at)
		if err != nil {
			return struct{}{}, err
		}
		u := session{Session: daily.Session{Owner: owner, Timezone: zone, At: at, Today: today}, ports: ports, cache: make(map[basis]*Snapshot)}
		return struct{}{}, fn(ctx, u)
	})
	return err
}

func (s *Service) RefreshOutlook(ctx context.Context, owner string) error {
	var prediction *expensePrediction
	if s.predictor != nil {
		var req expenseRequest
		err := s.scheduled(ctx, owner, func(ctx context.Context, u session) error {
			var err error
			req, err = u.prepareExpense(ctx)
			return err
		})
		if err == nil && req.input.Request.ID != "" {
			prediction = s.infer(ctx, req)
		}
	}
	return s.scheduled(ctx, owner, func(ctx context.Context, u session) error {
		_, err := u.outlook(ctx, true, prediction)
		return err
	})
}
