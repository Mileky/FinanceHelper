package notifications

import (
	"context"
	"crypto/sha256"
	"errors"
	"log/slog"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/notifications/internal/dbgen"
	"FinanceHelperBackend/internal/platform/postgres"
	"FinanceHelperBackend/internal/platform/validation"
)

func ValidateDevice(platform, token string) error {
	if platform != "ANDROID" && platform != "IOS" {
		return validation.Field(ErrInvalid, "platform", validation.Invalid)
	}
	if len(token) == 0 || len(token) > 4096 {
		return validation.Field(ErrInvalid, "token", validation.InvalidFormat)
	}
	for i := range len(token) {
		if token[i] < '!' || token[i] > '~' {
			return validation.Field(ErrInvalid, "token", validation.InvalidFormat)
		}
	}
	return nil
}

func (s *Service) RegisterDevice(ctx context.Context, owner, platform, token string) (Device, error) {
	user := postgres.EntityID(owner)
	if !user.Valid {
		return Device{}, ErrInvalid
	}
	if err := ValidateDevice(platform, token); err != nil {
		return Device{}, err
	}
	digest := sha256.Sum256([]byte(token))
	row, err := dbgen.New(s.pool).RegisterPushDevice(ctx, dbgen.RegisterPushDeviceParams{
		OwnerID: user, Platform: platform, TokenHash: digest[:],
	})
	if err != nil {
		return Device{}, err
	}
	return Device{ID: row.ID.String(), Platform: row.Platform, CreatedAt: row.CreatedAt.Time.UTC()}, nil
}

func (s *Service) RemoveDevice(ctx context.Context, owner, id string) error {
	user, device := postgres.EntityID(owner), postgres.EntityID(id)
	if !user.Valid {
		return ErrInvalid
	}
	if !device.Valid {
		return validation.Field(ErrInvalid, "id", validation.InvalidID)
	}
	count, err := dbgen.New(s.pool).RevokePushDevice(ctx, dbgen.RevokePushDeviceParams{OwnerID: user, ID: device})
	if err != nil {
		return err
	}
	if count == 0 {
		return ErrNotFound
	}
	return nil
}

type pushRecorder interface {
	record(context.Context, *dbgen.Queries, dbgen.LockPushAttemptRow) error
}

type localRecorder struct{}

func (localRecorder) record(ctx context.Context, q *dbgen.Queries, job dbgen.LockPushAttemptRow) error {
	return finishPush(ctx, q, job, "RECORDED", 0)
}

var (
	errInvalidDevice   = errors.New("invalid push device")
	errPushUnavailable = errors.New("push recorder unavailable")
)

func finishPush(ctx context.Context, q *dbgen.Queries, job dbgen.LockPushAttemptRow, state string, delay time.Duration) error {
	return q.FinishPushAttempt(ctx, dbgen.FinishPushAttemptParams{
		OwnerID: job.OwnerID, NotificationID: job.NotificationID, DeviceID: job.DeviceID, Attempt: job.Attempt,
		State: state, Delay: pgtype.Interval{Microseconds: delay.Microseconds(), Valid: true},
	})
}

type pushWorker struct {
	recorder pushRecorder
	work     *postgres.UnitOfWork[*dbgen.Queries, bool]
}

func newPushWorker(pool *pgxpool.Pool, recorder pushRecorder) *pushWorker {
	return &pushWorker{
		recorder: recorder,
		work: postgres.NewUnitOfWork[*dbgen.Queries, bool](pool, func(tx pgx.Tx) *dbgen.Queries {
			return dbgen.New(tx)
		}),
	}
}

func (w *pushWorker) step(ctx context.Context) (bool, error) {
	return w.work.Within(ctx, func(ctx context.Context, q *dbgen.Queries) (bool, error) {
		job, err := q.LockPushAttempt(ctx)
		if errors.Is(err, pgx.ErrNoRows) {
			return false, nil
		}
		if err != nil {
			return false, err
		}
		if !job.Eligible {
			return true, finishPush(ctx, q, job, "CANCELLED", 0)
		}
		err = w.recorder.record(ctx, q, job)
		switch {
		case err == nil:
			return true, nil
		case ctx.Err() != nil:
			return false, ctx.Err()
		case errors.Is(err, errInvalidDevice):
			_, err = q.RevokePushDevice(ctx, dbgen.RevokePushDeviceParams{OwnerID: job.OwnerID, ID: job.DeviceID})
			if err != nil {
				return false, err
			}
			return true, finishPush(ctx, q, job, "INVALID_DEVICE", 0)
		case !errors.Is(err, errPushUnavailable):
			return false, err
		case job.Attempt >= 3:
			return true, finishPush(ctx, q, job, "FAILED", 0)
		default:
			return true, finishPush(ctx, q, job, "RETRY", time.Second<<(job.Attempt-1))
		}
	})
}

func RunLocalPush(ctx context.Context, pool *pgxpool.Pool, log *slog.Logger) {
	worker := newPushWorker(pool, localRecorder{})
	for ctx.Err() == nil {
		attempt, cancel := context.WithTimeout(ctx, 3*time.Second)
		ok, err := worker.step(attempt)
		cancel()
		if err != nil && ctx.Err() == nil {
			log.WarnContext(ctx, "local push recorder unavailable")
		}
		if ok && err == nil {
			continue
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(time.Second):
		}
	}
}
