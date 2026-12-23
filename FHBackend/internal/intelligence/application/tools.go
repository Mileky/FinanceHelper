package application

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"regexp"
	"slices"
	"time"
	"unicode/utf8"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
)

var (
	ErrToolRejected = errors.New("invalid or forbidden tool call")
	ErrNoData       = errors.New("no authorized financial result available")
	ErrBusy         = errors.New("simulation capacity exhausted")
)

type FinancialQueries interface {
	MonthlySummary(ctx context.Context, ownerID, month string) (Summary, error)
	ExpenseForecast(ctx context.Context, ownerID, month string) (Forecast, error)
	SimulatePrepayment(ctx context.Context, ownerID, debtID string, extra money.Money) (Simulation, error)
}

type Summary struct{ Income, Expenses money.Money }
type Forecast struct {
	Expenses money.Money
	AsOf     time.Time
	Stale    bool
}
type Simulation struct{ InterestSaved money.Money }

type Fact struct {
	Tool   string            `json:"tool"`
	Kind   string            `json:"kind"`
	Values map[string]string `json:"values"`
	Text   string            `json:"text"`
}

type tool struct {
	prepare func(json.RawMessage) (execution, error)
}

type execution func(context.Context, identity.Principal) (Fact, error)

type ToolRegistry struct {
	tools map[string]tool
	specs []ToolSpec
	slots chan struct{}
}

type monthArgs struct {
	Month string `json:"month"`
}
type paymentArgs struct {
	DebtID string      `json:"debt_id"`
	Extra  money.Money `json:"extra"`
}

var uuid = regexp.MustCompile(`^[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$`)

func validMonth(a monthArgs) bool {
	d, err := time.Parse("2006-01", a.Month)
	return err == nil && d.Year() > 0
}

func validPayment(a paymentArgs) bool { return uuid.MatchString(a.DebtID) && a.Extra.IsPositive() }

func NewToolRegistry(q FinancialQueries, maxSimulations int) (*ToolRegistry, error) {
	if q == nil || maxSimulations < 1 || maxSimulations > 2 {
		return nil, errors.New("invalid financial queries or simulation limit")
	}
	r := &ToolRegistry{tools: make(map[string]tool), slots: make(chan struct{}, maxSimulations)}
	monthSchema := map[string]string{"month": `^[0-9]{4}-(0[1-9]|1[0-2])$`}
	register(r, "get_financial_summary", "Подтверждённые доходы и расходы за месяц в рублях.", false, monthSchema, validMonth,
		func(ctx context.Context, owner string, a monthArgs) (Fact, error) {
			v, err := q.MonthlySummary(ctx, owner, a.Month)
			if err != nil {
				return Fact{}, err
			}
			return Fact{Kind: "fact", Values: map[string]string{"month": a.Month, "income": v.Income.String(), "expenses": v.Expenses.String()},
				Text: fmt.Sprintf("Факт за %s. Доходы %s ₽, расходы %s ₽.", a.Month, v.Income, v.Expenses)}, nil
		})
	register(r, "get_expense_forecast", "Актуальная оценка расходов за месяц в рублях.", false, monthSchema, validMonth,
		func(ctx context.Context, owner string, a monthArgs) (Fact, error) {
			v, err := q.ExpenseForecast(ctx, owner, a.Month)
			if err != nil {
				return Fact{}, err
			}
			if v.Stale || v.AsOf.IsZero() {
				return Fact{}, ErrNoData
			}
			date := v.AsOf.Format(time.DateOnly)
			return Fact{Kind: "forecast", Values: map[string]string{"month": a.Month, "expenses": v.Expenses.String(), "as_of": date},
				Text: fmt.Sprintf("Прогноз расходов на %s по данным на %s — %s ₽.", a.Month, date, v.Expenses)}, nil
		})
	register(r, "simulate_debt_repayment", "Оценить экономию процентов при досрочном погашении. Сумма extra в рублях. Платёж не выполняется.", true,
		map[string]string{"debt_id": uuid.String(), "extra": `^(0|[1-9][0-9]{0,15})[.][0-9]{2}$`}, validPayment,
		func(ctx context.Context, owner string, a paymentArgs) (Fact, error) {
			v, err := q.SimulatePrepayment(ctx, owner, a.DebtID, a.Extra)
			if err != nil {
				return Fact{}, err
			}
			return Fact{Kind: "simulation", Values: map[string]string{"extra": a.Extra.String(), "interest_saved": v.InterestSaved.String()},
				Text: fmt.Sprintf("Сценарий досрочного взноса %s ₽. Расчётная экономия процентов %s ₽. Платёж не проведён.", a.Extra, v.InterestSaved)}, nil
		})
	return r, nil
}

func register[A any](r *ToolRegistry, name, description string, heavy bool, fields map[string]string, valid func(A) bool,
	run func(context.Context, string, A) (Fact, error)) {
	properties := make(map[string]map[string]string, len(fields))
	for k, pattern := range fields {
		properties[k] = map[string]string{"type": "string", "pattern": pattern}
	}
	schema, _ := json.Marshal(map[string]any{"type": "object", "properties": properties, "required": slices.Sorted(maps.Keys(fields)), "additionalProperties": false})
	spec := ToolSpec{Name: name, Description: description, Parameters: schema}
	r.specs = append(r.specs, spec)
	r.tools[name] = tool{prepare: func(raw json.RawMessage) (execution, error) {
		var args A
		if !validObject(raw, fields) || json.Unmarshal(raw, &args) != nil || !valid(args) {
			return nil, ErrToolRejected
		}
		return func(ctx context.Context, p identity.Principal) (Fact, error) {
			if heavy {
				select {
				case r.slots <- struct{}{}:
					defer func() { <-r.slots }()
				default:
					return Fact{}, ErrBusy
				}
			}
			fact, err := run(ctx, p.UserID, args)
			if err != nil {
				return Fact{}, ErrNoData
			}
			fact.Tool = name
			return fact, nil
		}, nil
	}}
}

func validObject(raw []byte, fields map[string]string) bool {
	if len(raw) > 4096 || !utf8.Valid(raw) {
		return false
	}
	dec := json.NewDecoder(bytes.NewReader(raw))
	if tok, err := dec.Token(); err != nil || tok != json.Delim('{') {
		return false
	}
	seen := make(map[string]bool, len(fields))
	for dec.More() {
		key, err := dec.Token()
		s, ok := key.(string)
		if err != nil || !ok || fields[s] == "" || seen[s] {
			return false
		}
		seen[s] = true
		v, err := dec.Token()
		if _, ok := v.(string); err != nil || !ok {
			return false
		}
	}
	end, err := dec.Token()
	if err != nil || end != json.Delim('}') || len(seen) != len(fields) {
		return false
	}
	_, err = dec.Token()
	return errors.Is(err, io.EOF)
}
