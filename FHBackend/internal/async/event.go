package async

import (
	"encoding/json"
	"errors"
	"regexp"
	"time"
)

const (
	Exchange      = "finance.events"
	MaxBody       = 64 << 10
	Analytics     = "analytics"
	Forecasts     = "ml-jobs"
	Imports       = "imports"
	Scheduler     = "scheduler"
	Notifications = "notifications"
)

var (
	ErrPermanent = errors.New("invalid or unsupported event")
	ErrLeaseLost = errors.New("outbox lease lost")
	ErrDelivery  = errors.New("delivery not confirmed")
	uuidPattern  = regexp.MustCompile(`^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$`)
)

func ActiveQueue(name string) bool {
	return name == Forecasts || name == Analytics || name == Scheduler || name == Imports || name == Notifications
}

func Queues() []string {
	return []string{Analytics, Scheduler, Imports, Forecasts, Notifications}
}

func ValidID(s string) bool {
	return uuidPattern.MatchString(s) && s != "00000000-0000-0000-0000-000000000000"
}

type Event struct {
	ID            string    `json:"event_id"`
	Type          string    `json:"event_type"`
	Version       int       `json:"event_version"`
	AggregateID   string    `json:"aggregate_id"`
	OwnerID       string    `json:"owner_id,omitempty"`
	CorrelationID string    `json:"correlation_id"`
	OccurredAt    time.Time `json:"occurred_at"`
	Data          Data      `json:"data"`
}

type Data struct {
	OperationID  string `json:"operation_id,omitempty"`
	Revision     int64  `json:"revision,omitempty"`
	BusinessDate string `json:"business_date,omitempty"`
	AffectedFrom string `json:"affected_from,omitempty"`
	Job          string `json:"job,omitempty"`
	Slot         string `json:"slot,omitempty"`
}

type Claim struct {
	Event    Event
	Token    string
	Attempt  int
	Rejected bool
}

type Message struct {
	Body                    []byte
	ID, Type, CorrelationID string
	Attempt                 int
}

func (e Event) Queue() string {
	switch e.Type {
	case "ml.forecast.requested":
		return Forecasts
	case "finance.ledger.committed", "finance.operation.posted", "finance.operation.corrected",
		"finance.operation.refunded", "finance.operation.deleted", "finance.operation.reconciled", "debts.payment.confirmed",
		"planning.plan.approved":
		return Analytics
	case "imports.batch.confirmed", "imports.batch.enrich":
		return Imports
	case "scheduler.tick":
		return Scheduler
	case "calendar.occurrence.due", "calendar.occurrence.matched", "budget.threshold.changed",
		"planning.allocation.reduced", "debts.installment.upcoming", "debts.installment.overdue":
		return Notifications
	}
	return ""
}

func (e Event) Validate() error {
	if e.Version != 1 || !ValidID(e.ID) || !ValidID(e.AggregateID) || !ValidID(e.CorrelationID) || e.OccurredAt.IsZero() || e.Queue() == "" {
		return ErrPermanent
	}
	d := e.Data
	if e.Queue() == Scheduler {
		slot, err := time.Parse(time.RFC3339, d.Slot)
		if err != nil || slot.IsZero() || slot.UTC().Format(time.RFC3339) != d.Slot || slot.Minute() != 0 || slot.Second() != 0 ||
			e.OwnerID != "" || (d.Job != "hourly" && d.Job != "daily") || (d.Job == "daily" && slot.Hour() != 0) ||
			d != (Data{Job: d.Job, Slot: d.Slot}) {
			return ErrPermanent
		}
		return nil
	}
	if !ValidID(e.OwnerID) {
		return ErrPermanent
	}
	if e.Queue() == Forecasts {
		if d != (Data{}) || e.AggregateID != e.CorrelationID {
			return ErrPermanent
		}
		return nil
	}
	if e.Queue() == Imports || e.Type == "budget.threshold.changed" || e.Type == "debts.payment.confirmed" ||
		e.Type == "planning.plan.approved" || e.Type == "planning.allocation.reduced" {
		if d.Revision < 1 || d != (Data{Revision: d.Revision}) {
			return ErrPermanent
		}
		return nil
	}
	if e.Type == "calendar.occurrence.matched" {
		if !ValidID(d.OperationID) || d.Revision < 1 || d != (Data{OperationID: d.OperationID, Revision: d.Revision}) {
			return ErrPermanent
		}
		return nil
	}
	if e.Type == "finance.ledger.committed" || e.Type == "calendar.occurrence.due" ||
		e.Type == "debts.installment.upcoming" || e.Type == "debts.installment.overdue" {
		if d != (Data{}) {
			return ErrPermanent
		}
		return nil
	}
	if d.OperationID != e.AggregateID || d.Revision < 1 || d.Job != "" || d.Slot != "" {
		return ErrPermanent
	}
	if d.AffectedFrom == "" {
		d.AffectedFrom = d.BusinessDate
	}
	for _, date := range []string{d.BusinessDate, d.AffectedFrom} {
		t, err := time.Parse(time.DateOnly, date)
		if err != nil || t.Year() < 1 || t.IsZero() {
			return ErrPermanent
		}
	}
	if d.AffectedFrom > d.BusinessDate {
		return ErrPermanent
	}
	return nil
}

func (e Event) Message() (Message, error) {
	if err := e.Validate(); err != nil {
		return Message{}, err
	}
	e.OccurredAt = e.OccurredAt.UTC()
	body, err := json.Marshal(e)
	if err != nil || len(body) > MaxBody {
		return Message{}, ErrPermanent
	}
	return Message{Body: body, ID: e.ID, Type: e.Type, CorrelationID: e.CorrelationID}, nil
}

func Decode(m Message) (Event, error) {
	var wire struct {
		Event
		Data *Data `json:"data"`
	}
	if len(m.Body) == 0 || len(m.Body) > MaxBody || m.Attempt < 0 || json.Unmarshal(m.Body, &wire) != nil || wire.Data == nil {
		return Event{}, ErrPermanent
	}
	e := wire.Event
	e.Data = *wire.Data
	if e.Validate() != nil ||
		m.ID != e.ID || m.Type != e.Type || m.CorrelationID != e.CorrelationID {
		return Event{}, ErrPermanent
	}
	return e, nil
}
