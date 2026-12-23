package diagnostics

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/async"
	"FinanceHelperBackend/internal/async/diagnostics/internal/dbgen"
	asyncdb "FinanceHelperBackend/internal/async/postgres"
)

type Service struct {
	q     *dbgen.Queries
	store *asyncdb.Store
}

func New(pool *pgxpool.Pool) *Service { return &Service{q: dbgen.New(pool), store: asyncdb.New(pool)} }

func (s *Service) DataPresent(ctx context.Context, id pgtype.UUID) (bool, error) {
	return s.q.CheckAsyncData(ctx, id)
}

func (s *Service) Observe(ctx context.Context, component, outcome string, elapsed time.Duration) error {
	return s.q.RecordDelivery(ctx, dbgen.RecordDeliveryParams{Component: component, Outcome: outcome, DurationMs: elapsed.Milliseconds()})
}

type Inspector interface {
	Depth(context.Context, string) (int, error)
}

type Counter struct {
	Component  string `json:"component"`
	Outcome    string `json:"outcome"`
	Count      int64  `json:"count"`
	DurationMS int64  `json:"duration_ms_total"`
}

type Queue struct {
	Active        bool  `json:"active"`
	Ready         *int  `json:"ready"`
	DLQ           *int  `json:"dlq"`
	Waiting       int64 `json:"waiting_for_effect"`
	OldestSeconds int64 `json:"lag_seconds"`
}

type Report struct {
	HourlyPending      int64            `json:"hourly_pending"`
	HourlyFailed       int64            `json:"hourly_failed"`
	DailyPending       int64            `json:"daily_pending"`
	DailyFailed        int64            `json:"daily_failed"`
	DailyMonthsPending int64            `json:"daily_months_pending"`
	StaleMonths        int64            `json:"stale_months"`
	FailedMonths       int64            `json:"failed_months"`
	ExpiredRefreshes   int64            `json:"expired_refreshes"`
	BrokerAvailable    bool             `json:"broker_available"`
	Pending            int64            `json:"outbox_pending"`
	Leased             int64            `json:"outbox_leased"`
	ExpiredLeases      int64            `json:"outbox_expired_leases"`
	Failed             int64            `json:"outbox_failed"`
	Published          int64            `json:"outbox_published"`
	OldestSeconds      int64            `json:"outbox_lag_seconds"`
	Inbox              int64            `json:"inbox"`
	UncertainReplays   int64            `json:"uncertain_replays"`
	Queues             map[string]Queue `json:"queues"`
	Counters           []Counter        `json:"counters"`
	Alerts             []string         `json:"alerts"`
}

func (s *Service) Status(ctx context.Context, broker Inspector) (Report, error) {
	status, err := s.q.DeliveryStatus(ctx)
	if err != nil {
		return Report{}, err
	}
	counters, err := s.q.DeliveryCounters(ctx)
	if err != nil {
		return Report{}, err
	}
	waiting, err := s.q.Unprocessed(ctx)
	if err != nil {
		return Report{}, err
	}
	r := Report{HourlyPending: status.HourlyPending, HourlyFailed: status.HourlyFailed,
		DailyPending: status.DailyPending, DailyFailed: status.DailyFailed, DailyMonthsPending: status.DailyMonthsPending,
		BrokerAvailable: broker != nil, Pending: status.Pending, Leased: status.Leased,
		ExpiredLeases: status.ExpiredLeases, Failed: status.Failed, Published: status.Published,
		OldestSeconds: status.OldestSeconds, Inbox: status.Inbox, UncertainReplays: status.UncertainReplays,
		StaleMonths: status.StaleMonths, FailedMonths: status.FailedMonths, ExpiredRefreshes: status.ExpiredRefreshes,
		Queues: make(map[string]Queue), Counters: []Counter{}, Alerts: []string{}}
	for _, c := range counters {
		r.Counters = append(r.Counters, Counter{c.Component, c.Outcome, c.Count, c.DurationMs})
	}
	for _, q := range waiting {
		r.Queues[q.Consumer] = Queue{Waiting: q.Waiting, OldestSeconds: q.OldestSeconds}
	}
	alert := func(condition bool, name string) {
		if condition {
			r.Alerts = append(r.Alerts, name)
		}
	}
	alert(r.HourlyFailed > 0, "scheduler.hourly_failed")
	alert(r.DailyFailed > 0, "scheduler.daily_failed")
	alert(r.ExpiredLeases > 0, "outbox.expired_lease")
	alert(r.Failed > 0, "outbox.failed")
	alert(r.FailedMonths > 0, "analytics.failed")
	alert(r.ExpiredRefreshes > 0, "analytics.expired_refresh")
	alert(r.UncertainReplays > 0, "replay.incomplete")
	alert(r.OldestSeconds >= 60, "outbox.lag")
	for _, name := range async.Queues() {
		q := r.Queues[name]
		q.Active = async.ActiveQueue(name)
		if r.BrokerAvailable {
			ready, err1 := broker.Depth(ctx, name)
			dlq, err2 := broker.Depth(ctx, name+".dlq")
			if err1 != nil || err2 != nil {
				r.BrokerAvailable = false
			} else {
				q.Ready, q.DLQ = &ready, &dlq
				alert(dlq > 0, name+".dlq")
			}
		}
		if q.Active {
			alert(q.OldestSeconds >= 60, name+".lag")
		}
		r.Queues[name] = q
	}
	alert(!r.BrokerAvailable, "broker.unavailable")
	return r, nil
}

type JobState struct {
	Job, State string
	Total      int64
}

func (s *Service) JobStates(ctx context.Context) ([]JobState, error) {
	rows, err := s.q.JobStates(ctx)
	if err != nil {
		return nil, err
	}
	result := make([]JobState, len(rows))
	for i, r := range rows {
		result[i] = JobState(r)
	}
	return result, nil
}
