package postgres

import (
	"context"
	"errors"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

func IsTimeout(err error) bool {
	pg, ok := errors.AsType[*pgconn.PgError](err)
	return errors.Is(err, context.DeadlineExceeded) || pgconn.Timeout(err) ||
		ok && (pg.Code == "55P03" || pg.Code == "57014")
}

func Open(ctx context.Context, dsn string) (*pgxpool.Pool, error) {
	return OpenTraced(ctx, dsn, nil)
}

func OpenTraced(ctx context.Context, dsn string, tracer pgx.QueryTracer) (*pgxpool.Pool, error) {
	return openPool(ctx, dsn, tracer, nil)
}

func OpenAPI(ctx context.Context, dsn string, tracer pgx.QueryTracer) (*pgxpool.Pool, error) {
	return openPool(ctx, dsn, tracer, setAPILimits)
}

func setAPILimits(ctx context.Context, conn *pgx.Conn) error {
	_, err := conn.Exec(ctx, `
		SELECT set_config(name, least(nullif(setting::int, 0),
			CASE name WHEN 'lock_timeout' THEN 3000 ELSE 12000 END)::text, false)
		FROM pg_catalog.pg_settings WHERE name IN ('lock_timeout','statement_timeout')`)
	return err
}

func openPool(ctx context.Context, dsn string, tracer pgx.QueryTracer, afterConnect func(context.Context, *pgx.Conn) error) (*pgxpool.Pool, error) {
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		return nil, errors.New("invalid DATABASE_URL or pool settings")
	}
	cfg.ConnConfig.Tracer = tracer
	cfg.AfterConnect = afterConnect
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		return nil, errors.New("could not initialize PostgreSQL pool")
	}
	if err := pool.Ping(ctx); err != nil {
		pool.Close()
		return nil, errors.New("PostgreSQL startup check failed")
	}
	return pool, nil
}
