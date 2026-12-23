package postgres

import (
	"context"
	"errors"
	"fmt"
	"math/rand/v2"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

var ErrCommitUnknown = errors.New("transaction commit outcome unknown")

var errRollback = errors.New("transaction rollback failed")

type UnitOfWork[P, R any] struct {
	begin func(context.Context, pgx.TxOptions) (pgx.Tx, error)
	bind  func(pgx.Tx) P
}

func NewUnitOfWork[P, R any](pool *pgxpool.Pool, bind func(pgx.Tx) P) *UnitOfWork[P, R] {
	return &UnitOfWork[P, R]{begin: pool.BeginTx, bind: bind}
}

func (u *UnitOfWork[P, R]) Within(ctx context.Context, fn func(context.Context, P) (R, error)) (R, error) {
	return u.within(ctx, pgx.ReadCommitted, fn)
}

func (u *UnitOfWork[P, R]) within(ctx context.Context, isolation pgx.TxIsoLevel, fn func(context.Context, P) (R, error)) (result R, err error) {
	var zero R
	if err := ctx.Err(); err != nil {
		return zero, err
	}
	tx, err := u.begin(ctx, pgx.TxOptions{IsoLevel: isolation})
	if err != nil {
		return zero, fmt.Errorf("begin transaction: %w", err)
	}
	closed := false
	defer func() {
		if closed {
			return
		}
		cleanup, cancel := context.WithTimeout(context.WithoutCancel(ctx), 2*time.Second)
		defer cancel()
		if rb := tx.Rollback(cleanup); rb != nil && !errors.Is(rb, pgx.ErrTxClosed) {
			err = errors.Join(err, fmt.Errorf("%w: %w", errRollback, rb))
		}
	}()
	if err := ctx.Err(); err != nil {
		return zero, err
	}
	result, err = fn(ctx, u.bind(tx))
	if err != nil {
		return zero, err
	}
	if err := ctx.Err(); err != nil {
		return zero, err
	}
	err = tx.Commit(ctx)
	closed = true
	if err != nil {
		return zero, commitError(err)
	}
	return result, nil
}

func commitError(err error) error {
	if errors.Is(err, pgx.ErrTxCommitRollback) || pgconn.SafeToRetry(err) {
		return fmt.Errorf("commit transaction: %w", err)
	}
	if e, ok := errors.AsType[*pgconn.PgError](err); ok && !strings.HasPrefix(e.Code, "08") &&
		e.Code != "40003" && e.Severity != "FATAL" && e.Severity != "PANIC" {
		return fmt.Errorf("commit transaction: %w", err)
	}
	return fmt.Errorf("%w: %w", ErrCommitUnknown, err)
}

func (u *UnitOfWork[P, R]) WithinIdempotent(ctx context.Context, fn func(context.Context, P) (R, error)) (R, error) {
	return u.retry(ctx, pgx.ReadCommitted, fn)
}

func (u *UnitOfWork[P, R]) WithinSnapshot(ctx context.Context, fn func(context.Context, P) (R, error)) (R, error) {
	return u.retry(ctx, pgx.RepeatableRead, fn)
}

func (u *UnitOfWork[P, R]) retry(ctx context.Context, isolation pgx.TxIsoLevel, fn func(context.Context, P) (R, error)) (R, error) {
	const maxAttempts = 3
	for attempt := 1; ; attempt++ {
		result, err := u.within(ctx, isolation, fn)
		if err == nil || attempt == maxAttempts || !retryTransaction(err) {
			return result, err
		}
		base := 5 * time.Millisecond << (attempt - 1)
		select {
		case <-ctx.Done():
			var zero R
			return zero, ctx.Err()
		case <-time.After(base + rand.N(base)):
		}
	}
}

func retryTransaction(err error) bool {
	if errors.Is(err, ErrCommitUnknown) || errors.Is(err, errRollback) ||
		errors.Is(err, context.Canceled) || errors.Is(err, context.DeadlineExceeded) {
		return false
	}
	e, ok := errors.AsType[*pgconn.PgError](err)
	return ok && (e.Code == "40001" || e.Code == "40P01")
}
