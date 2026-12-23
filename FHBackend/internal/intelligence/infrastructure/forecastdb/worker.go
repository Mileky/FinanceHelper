package forecastdb

import (
	"context"
	"encoding/json"
	"errors"
	"math/rand/v2"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/async"
	"FinanceHelperBackend/internal/intelligence/forecast"
)

type Worker struct {
	pool   *pgxpool.Pool
	client forecast.ExpenseForecaster
}

func New(pool *pgxpool.Pool, client forecast.ExpenseForecaster) *Worker { return &Worker{pool, client} }

func (w *Worker) Process(ctx context.Context, e async.Event) error {
	var raw []byte
	var artifact, version, status string
	var attempts int
	err := w.pool.QueryRow(ctx, `SELECT request,artifact_sha256,version,status,attempts FROM ml_forecast_jobs
 WHERE owner_id=$1 AND id=$2 AND created_at=$3`, e.OwnerID, e.AggregateID, e.OccurredAt).Scan(&raw, &artifact, &version, &status, &attempts)
	if errors.Is(err, pgx.ErrNoRows) {
		return async.ErrPermanent
	}
	if err != nil {
		return err
	}
	if status != "PENDING" {
		return nil
	}
	var req forecast.Request
	if json.Unmarshal(raw, &req) != nil || req.ID != e.AggregateID || req.Schema != forecast.Schema || req.Version != version {
		return async.ErrPermanent
	}
	deadline := e.OccurredAt.Add(12 * time.Second)
	if time.Until(deadline) <= 0 {
		return w.finish(ctx, e, "EXPIRED", nil)
	}
	if w.client == nil {
		return w.finish(ctx, e, "UNAVAILABLE", nil)
	}
	for attempts < 2 {
		tag, err := w.pool.Exec(ctx, `UPDATE ml_forecast_jobs SET attempts=attempts+1
   WHERE owner_id=$1 AND id=$2 AND status='PENDING' AND attempts=$3`, e.OwnerID, e.AggregateID, attempts)
		if err != nil || tag.RowsAffected() == 0 {
			return err
		}
		attempts++
		if !time.Now().Before(deadline) {
			return w.finish(ctx, e, "EXPIRED", nil)
		}
		call, cancel := context.WithDeadline(ctx, deadline)
		out, callErr := w.client.Predict(call, req, artifact)
		cancel()
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if !time.Now().Before(deadline) {
			return w.finish(ctx, e, "EXPIRED", nil)
		}
		if callErr == nil {
			if out.Validate(req, artifact) != nil {
				return w.finish(ctx, e, "INVALID_RESPONSE", nil)
			}
			data, err := json.Marshal(out)
			if err != nil {
				return err
			}
			return w.finish(ctx, e, out.Status, data)
		}
		if errors.Is(callErr, forecast.ErrResponse) {
			return w.finish(ctx, e, "INVALID_RESPONSE", nil)
		}
		pause := time.Duration(200+rand.IntN(201)) * time.Millisecond
		if attempts >= 2 || !errors.Is(callErr, forecast.ErrTemporary) || time.Until(deadline) < pause+10*time.Second {
			break
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(pause):
		}
	}
	return w.finish(ctx, e, "UNAVAILABLE", nil)
}

func (w *Worker) finish(ctx context.Context, e async.Event, status string, body []byte) error {
	return pgx.BeginFunc(ctx, w.pool, func(tx pgx.Tx) error {
		var owner string
		err := tx.QueryRow(ctx, "SELECT id::text FROM users WHERE id=$1 FOR UPDATE", e.OwnerID).Scan(&owner)
		if errors.Is(err, pgx.ErrNoRows) {
			return nil
		}
		if err != nil {
			return err
		}
		_, err = tx.Exec(ctx, `UPDATE ml_forecast_jobs j SET response=$3,finished_at=clock_timestamp(),
   status=CASE WHEN $4::text IN ('SUCCESS','INSUFFICIENT_DATA') AND (
      f.as_of <> timezone(coalesce(nullif(u.timezone,''),'UTC'),clock_timestamp())::date OR
      f.inputs->>'Zone' IS DISTINCT FROM coalesce(nullif(u.timezone,''),'UTC') OR
      (f.inputs->>'Ledger')::bigint IS DISTINCT FROM
        (SELECT coalesce(max(sequence),0) FROM ledger_transactions WHERE owner_id=j.owner_id)
   ) THEN 'STALE' ELSE $4 END FROM financial_forecasts f,users u
   WHERE j.id=$1 AND j.owner_id=$2 AND u.id=j.owner_id AND f.id=j.forecast_id
     AND f.owner_id=j.owner_id AND j.status='PENDING'`, e.AggregateID, e.OwnerID, body, status)
		if err != nil {
			return err
		}
		_, err = tx.Exec(ctx, `INSERT INTO processed_inbox_events(consumer,event_id,owner_id)
   VALUES('ml-jobs',$1,$2) ON CONFLICT DO NOTHING`, e.ID, e.OwnerID)
		return err
	})
}
