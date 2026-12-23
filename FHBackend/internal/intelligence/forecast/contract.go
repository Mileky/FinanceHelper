package forecast

import (
	"context"
	"errors"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
)

const Schema = "expense-total-v1"
const Requested = "ml.forecast.requested"

var (
	ErrResponse    = errors.New("incompatible forecast")
	ErrTemporary   = errors.New("temporary forecast failure")
	ErrUnavailable = errors.New("forecast unavailable")
)

type Day struct {
	Date      string      `json:"date"`
	Observed  bool        `json:"observed"`
	Purchases money.Money `json:"purchases"`
	Refunds   money.Money `json:"refunds"`
	Count     int         `json:"purchase_count"`
	Largest   money.Money `json:"max_purchase"`
}

type Period struct {
	Type string `json:"type"`
	From string `json:"from"`
	To   string `json:"to"`
}

func Periods(asOf time.Time) []Period {
	start := time.Date(asOf.Year(), asOf.Month(), 1, 0, 0, 0, 0, time.UTC)
	next := start.AddDate(0, 1, 0)
	var periods []Period
	if asOf.Day() < next.AddDate(0, 0, -1).Day() {
		periods = append(periods, Period{"CURRENT_REMAINDER", asOf.AddDate(0, 0, 1).Format(time.DateOnly), next.AddDate(0, 0, -1).Format(time.DateOnly)})
	}
	return append(periods, Period{"NEXT_MONTH", next.Format(time.DateOnly), next.AddDate(0, 1, -1).Format(time.DateOnly)})
}

type Request struct {
	Schema   string   `json:"schema_version"`
	Version  string   `json:"requested_model_version"`
	ID       string   `json:"request_id"`
	Date     string   `json:"as_of"`
	Currency string   `json:"currency"`
	History  []Day    `json:"history"`
	Periods  []Period `json:"periods"`
}

type Input struct {
	Request  Request
	Artifact string
	Ledger   int64
}

type Interval struct {
	Coverage float64      `json:"nominal_coverage"`
	Lower    *money.Money `json:"lower"`
	Upper    *money.Money `json:"upper"`
}

type Estimate struct {
	Period
	Prediction *money.Money `json:"predicted_total_consumption"`
	Interval   Interval     `json:"interval"`
}

type Result struct {
	Schema      string     `json:"schema_version"`
	Version     string     `json:"model_version"`
	Artifact    string     `json:"artifact_sha256"`
	ID          string     `json:"request_id"`
	Date        string     `json:"as_of"`
	Currency    string     `json:"currency"`
	Status      string     `json:"status"`
	RefundFloor *bool      `json:"refund_floor_applied"`
	Forecasts   []Estimate `json:"forecasts"`
}

func (r Result) Validate(req Request, artifact string) error {
	if r.Schema != Schema || r.ID != req.ID || r.Version != req.Version || r.Artifact != artifact || r.Date != req.Date || r.Currency != "RUB" || r.RefundFloor == nil || r.Forecasts == nil {
		return ErrResponse
	}
	if r.Status == "INSUFFICIENT_DATA" && len(r.Forecasts) == 0 {
		return nil
	}
	if r.Status != "SUCCESS" || len(r.Forecasts) != len(req.Periods) || len(r.Forecasts) == 0 {
		return ErrResponse
	}
	for i, v := range r.Forecasts {
		b := v.Interval
		if v.Period != req.Periods[i] || v.Prediction == nil || v.Prediction.Kopecks() < 0 || b.Coverage != 0.9 || b.Lower == nil || b.Upper == nil || b.Lower.Kopecks() < 0 || b.Upper.Compare(*b.Lower) < 0 {
			return ErrResponse
		}
	}
	return nil
}

type ExpenseForecaster interface {
	Predict(context.Context, Request, string) (Result, error)
}
