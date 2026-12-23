package plandb

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"time"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/intelligence/infrastructure/forecastdb"
	"FinanceHelperBackend/internal/planning/application/plans"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
)

type shadowStore struct {
	*Store
	version string
}

func NewShadow(tx pgx.Tx, version string) *shadowStore { return &shadowStore{New(tx), version} }

func (s *shadowStore) SaveOutlook(ctx context.Context, owner string, run plans.Outlook, input []byte) (plans.Outlook, error) {
	saved, err := s.Store.SaveOutlook(ctx, owner, run, input)
	if err != nil {
		return saved, err
	}
	if err := pgx.BeginFunc(ctx, s.tx, func(tx pgx.Tx) error {
		return forecastdb.Enqueue(ctx, tx, owner, saved.ID, saved.AsOf, s.version)
	}); err != nil {
		slog.WarnContext(ctx, "shadow forecast was not queued")
	}
	return saved, nil
}

func (s *Store) SaveOutlook(ctx context.Context, owner string, run plans.Outlook, input []byte) (plans.Outlook, error) {
	raw, err := json.Marshal(run)
	if err != nil {
		return run, err
	}
	_, err = s.tx.Exec(ctx, `INSERT INTO financial_forecasts(owner_id,as_of,generated_at,fingerprint,inputs,snapshot)
 VALUES($1,$2::text::date,$3,decode($4,'hex'),$5,$6) ON CONFLICT(owner_id,fingerprint) DO NOTHING`,
		platformdb.EntityID(owner), run.AsOf, run.GeneratedAt, run.Basis, input, raw)
	if err != nil {
		return run, err
	}
	err = s.tx.QueryRow(ctx, `SELECT id::text,generated_at FROM financial_forecasts
 WHERE owner_id=$1 AND fingerprint=decode($2,'hex')`, platformdb.EntityID(owner), run.Basis).Scan(&run.ID, &run.GeneratedAt)
	return run, err
}

func (s *Store) Outlooks(ctx context.Context, owner string, f daily.Filter) ([]plans.Outlook, error) {
	limit, err := f.PageSize()
	if err != nil {
		return nil, err
	}
	rows, err := s.tx.Query(ctx, `SELECT id::text,snapshot,coalesce(inputs->>'InputBasis','') FROM financial_forecasts
 WHERE owner_id=$1 AND ($2::uuid IS NULL OR (generated_at,id)<(SELECT generated_at,id FROM financial_forecasts WHERE owner_id=$1 AND id=$2))
 ORDER BY generated_at DESC,id DESC LIMIT $3`, platformdb.EntityID(owner), platformdb.EntityID(f.Cursor), limit+1)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	runs := []plans.Outlook{}
	for rows.Next() {
		var raw []byte
		var v plans.Outlook
		if err = rows.Scan(&v.ID, &raw, &v.InputBasis); err != nil {
			return nil, err
		}
		if err = json.Unmarshal(raw, &v); err != nil {
			return nil, err
		}
		runs = append(runs, v)
	}
	return runs, rows.Err()
}

func (s *Store) OutlookClock(ctx context.Context, owner string) (string, time.Time, error) {
	var zone string
	var at time.Time
	err := s.tx.QueryRow(ctx, `SELECT coalesce(timezone,'UTC'),clock_timestamp() FROM users u
 WHERE id=$1 AND status='active' AND email_verified_at IS NOT NULL AND EXISTS
 (SELECT 1 FROM financial_forecasts WHERE owner_id=u.id)`, platformdb.EntityID(owner)).Scan(&zone, &at)
	if errors.Is(err, pgx.ErrNoRows) {
		return "", time.Time{}, nil
	}
	return zone, at, err
}

func DueOutlooks(ctx context.Context, pool *pgxpool.Pool, after string) ([]string, error) {
	rows, err := pool.Query(ctx, `SELECT u.id::text FROM users u WHERE u.status='active' AND u.email_verified_at IS NOT NULL
 AND ($1::uuid IS NULL OR u.id>$1)
 AND (SELECT f.as_of FROM financial_forecasts f WHERE f.owner_id=u.id ORDER BY generated_at DESC,id DESC LIMIT 1)
 < timezone(coalesce(nullif(u.timezone,''),'UTC'),now())::date ORDER BY u.id LIMIT 50`, platformdb.EntityID(after))
	if err != nil {
		return nil, err
	}
	return pgx.CollectRows(rows, pgx.RowTo[string])
}
