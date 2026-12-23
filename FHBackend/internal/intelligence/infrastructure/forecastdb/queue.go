package forecastdb

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/intelligence/forecast"
)

const historySQL = `
WITH receipts AS (
 SELECT business_date AS day,kind='EXPENSE' AS purchase,amount
 FROM financial_operations WHERE owner_id=$1 AND deleted_at IS NULL
 AND kind IN ('EXPENSE','REFUND') AND business_date >= $2::date-365 AND business_date < $2
 UNION ALL
 SELECT business_date,kind='PURCHASE',amount FROM active_debt_facts
 WHERE owner_id=$1 AND kind IN ('PURCHASE','REFUND') AND business_date >= $2::date-365 AND business_date < $2
)
SELECT day,coalesce(sum(amount) FILTER(WHERE purchase),0.00)::text,
 coalesce(sum(amount) FILTER(WHERE NOT purchase),0.00)::text,
 count(*) FILTER(WHERE purchase),coalesce(max(amount) FILTER(WHERE purchase),0.00)::text
FROM receipts GROUP BY day ORDER BY day`

func history(ctx context.Context, tx pgx.Tx, owner string, day time.Time) ([]forecast.Day, error) {
	rows, err := tx.Query(ctx, historySQL, owner, day)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	days := make([]forecast.Day, 365)
	for i := range days {
		days[i].Date = day.AddDate(0, 0, i-365).Format(time.DateOnly)
	}
	for rows.Next() {
		var at time.Time
		var purchases, refunds, largest string
		var count int
		if err := rows.Scan(&at, &purchases, &refunds, &count, &largest); err != nil {
			return nil, err
		}
		i := len(days) - int(day.Sub(at)/(24*time.Hour))
		if i < 0 || i >= len(days) {
			return nil, errors.New("date outside ML history")
		}
		d := &days[i]
		d.Observed = true
		d.Count = count
		if d.Purchases, err = money.Parse(purchases); err != nil {
			return nil, err
		}
		if d.Refunds, err = money.Parse(refunds); err != nil {
			return nil, err
		}
		if d.Largest, err = money.Parse(largest); err != nil {
			return nil, err
		}
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	for i := 1; i < len(days); i++ {
		days[i].Observed = days[i].Observed || days[i-1].Observed
	}
	return days, nil
}

func prepare(ctx context.Context, tx pgx.Tx, owner, asOf, version string) (forecast.Input, error) {
	var in forecast.Input
	var requestID, selected string
	err := tx.QueryRow(ctx, `SELECT version, artifact_sha256, gen_random_uuid()::text,
 (SELECT coalesce(max(sequence),0) FROM ledger_transactions WHERE owner_id=$3)
 FROM model_registry WHERE task='expense_forecast' AND schema_version=$2
 AND (($1='' AND status='ACTIVE') OR (version=$1 AND $1<>'' AND status IN ('STAGING','ACTIVE')))`,
		version, forecast.Schema, owner).Scan(&selected, &in.Artifact, &requestID, &in.Ledger)
	if err != nil {
		return in, err
	}
	d, err := time.Parse(time.DateOnly, asOf)
	if err != nil {
		return in, err
	}
	days, err := history(ctx, tx, owner, d)
	if err != nil {
		return in, err
	}
	in.Request = forecast.Request{ID: requestID, Schema: forecast.Schema, Version: selected, Date: asOf, Currency: "RUB", History: days, Periods: forecast.Periods(d)}
	return in, nil
}

type Source struct{ Tx pgx.Tx }

func (s Source) Prepare(ctx context.Context, owner, asOf string) (forecast.Input, error) {
	return prepare(ctx, s.Tx, owner, asOf, "")
}

func (s Source) Active(ctx context.Context, version, artifact string) bool {
	err := pgx.BeginFunc(ctx, s.Tx, func(tx pgx.Tx) error {
		var ok bool
		return tx.QueryRow(ctx, `SELECT true FROM model_registry WHERE task='expense_forecast'
 AND schema_version=$1 AND version=$2 AND artifact_sha256=$3 AND status='ACTIVE'`,
			forecast.Schema, version, artifact).Scan(&ok)
	})
	return err == nil
}

func Enqueue(ctx context.Context, tx pgx.Tx, owner, id, asOf, version string) error {
	in, err := prepare(ctx, tx, owner, asOf, version)
	if err != nil {
		return err
	}
	raw, err := json.Marshal(in.Request)
	if err != nil {
		return err
	}
	_, err = tx.Exec(ctx, `WITH job AS (
 INSERT INTO ml_forecast_jobs(id,owner_id,forecast_id,version,artifact_sha256,request)
 VALUES ($1,$2,$3,$4,$5,$6) ON CONFLICT DO NOTHING
 RETURNING id,owner_id,created_at)
 INSERT INTO outbox_events(event_type,aggregate_id,owner_id,correlation_id,occurred_at,payload)
 SELECT $7,id,owner_id,id,created_at,'{}'::jsonb FROM job`, in.Request.ID, owner, id, in.Request.Version, in.Artifact, raw, forecast.Requested)
	return err
}
