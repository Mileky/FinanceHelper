package postgres

import (
	"context"
	"errors"
	"fmt"

	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/identity/infrastructure/postgres/internal/dbgen"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
	"github.com/jackc/pgx/v5/pgxpool"
)

type Store struct {
	pool *pgxpool.Pool
	q    *dbgen.Queries
}

var _ application.Store = (*Store)(nil)

func New(pool *pgxpool.Pool) *Store {
	return &Store{pool: pool, q: dbgen.New(pool)}
}

func (s *Store) transaction(ctx context.Context, run func(*dbgen.Queries) error) error {
	return s.write(ctx, func(tx pgx.Tx) error { return run(s.q.WithTx(tx)) })
}

func (s *Store) write(ctx context.Context, run func(pgx.Tx) error) error {
	work := platformdb.NewUnitOfWork[pgx.Tx, struct{}](s.pool, func(tx pgx.Tx) pgx.Tx { return tx })
	_, err := work.Within(ctx, func(_ context.Context, tx pgx.Tx) (struct{}, error) {
		return struct{}{}, run(tx)
	})
	if err != nil {
		return storeFailure("identity transaction", err)
	}
	return nil
}

func storeFailure(op string, err error) error {
	switch {
	case errors.Is(err, platformdb.ErrCommitUnknown):
		return application.ErrCommitUnknown
	case platformdb.IsTimeout(err):
		return context.DeadlineExceeded
	default:
		return fmt.Errorf("%s: %w", op, err)
	}
}

func (s *Store) UserByEmail(ctx context.Context, email string) (application.User, error) {
	user, err := s.q.UserByEmail(ctx, email)
	return userResult(user, err, application.ErrNotFound)
}

func (s *Store) UserForSession(ctx context.Context, p identity.Principal) (application.User, error) {
	user, err := s.q.UserForSession(ctx, dbgen.UserForSessionParams{
		UserID: platformdb.CanonicalUUID(p.UserID), SessionID: platformdb.CanonicalUUID(p.SessionID),
	})
	return userResult(user, err, application.ErrUnauthorized)
}

func userResult(user dbgen.User, err, missing error) (application.User, error) {
	if errors.Is(err, pgx.ErrNoRows) {
		return application.User{}, missing
	}
	if err != nil {
		return application.User{}, storeFailure("find identity user", err)
	}
	result := profile(user)
	result.PasswordHash = user.PasswordHash
	return result, nil
}

func profile(user dbgen.User) application.User {
	return application.User{
		ID: user.ID.String(), Email: user.Email, Verified: user.EmailVerifiedAt.Valid,
		Name: user.DisplayName, RegionCode: user.RegionCode.String,
		Timezone: user.Timezone.String, Revision: user.Version,
	}
}

func lockUser(ctx context.Context, q *dbgen.Queries, id pgtype.UUID) (dbgen.LockVerifiedUserRow, error) {
	user, err := q.LockVerifiedUser(ctx, id)
	if errors.Is(err, pgx.ErrNoRows) {
		return dbgen.LockVerifiedUserRow{}, application.ErrUnauthorized
	}
	return user, err
}

func lockActor(ctx context.Context, q *dbgen.Queries, p identity.Principal) (dbgen.LockVerifiedUserRow, error) {
	user, err := lockUser(ctx, q, platformdb.CanonicalUUID(p.UserID))
	if err != nil {
		return dbgen.LockVerifiedUserRow{}, err
	}
	return user, lockSession(ctx, q, user.ID, platformdb.CanonicalUUID(p.SessionID))
}
