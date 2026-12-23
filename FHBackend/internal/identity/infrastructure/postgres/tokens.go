package postgres

import (
	"context"
	"errors"

	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/identity/infrastructure/postgres/internal/dbgen"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
)

func (s *Store) Register(ctx context.Context, email, passwordHash string, token application.OneTime) (bool, error) {
	if token.Purpose != application.VerifyEmail {
		return false, application.ErrInvalidInput
	}
	var created bool
	err := s.transaction(ctx, func(q *dbgen.Queries) error {
		id, err := q.CreateUser(ctx, dbgen.CreateUserParams{Email: email, PasswordHash: passwordHash})
		if errors.Is(err, pgx.ErrNoRows) {
			return nil
		}
		if err != nil {
			return err
		}
		created = true
		return issue(ctx, q, id, token)
	})
	return created && err == nil, err
}

func (s *Store) Issue(ctx context.Context, email string, token application.OneTime) (bool, error) {
	if token.Purpose != application.VerifyEmail && token.Purpose != application.ResetPassword {
		return false, application.ErrInvalidInput
	}
	var eligible bool
	err := s.transaction(ctx, func(q *dbgen.Queries) error {
		id, err := q.LockUserForTokenIssue(ctx, dbgen.LockUserForTokenIssueParams{
			Email: email, Verified: token.Purpose == application.ResetPassword,
		})
		if errors.Is(err, pgx.ErrNoRows) {
			return nil
		}
		if err != nil {
			return err
		}
		eligible = true
		return issue(ctx, q, id, token)
	})
	return eligible && err == nil, err
}

func issue(ctx context.Context, q *dbgen.Queries, id pgtype.UUID, token application.OneTime) error {
	return q.ReplaceOneTimeToken(ctx, dbgen.ReplaceOneTimeTokenParams{
		UserID: id, Purpose: string(token.Purpose), TokenHash: token.Hash,
		ExpiresAt: pgtype.Timestamptz{Time: token.ExpiresAt, Valid: true},
	})
}

func consume(ctx context.Context, q *dbgen.Queries, purpose application.Purpose, hash []byte) (pgtype.UUID, error) {
	id, err := q.LockTokenOwner(ctx, dbgen.LockTokenOwnerParams{TokenHash: hash, Type: string(purpose)})
	if errors.Is(err, pgx.ErrNoRows) {
		return pgtype.UUID{}, application.ErrInvalidToken
	}
	if err != nil {
		return pgtype.UUID{}, err
	}
	n, err := q.ConsumeOneTimeToken(ctx, dbgen.ConsumeOneTimeTokenParams{
		UserID: id, Type: string(purpose), TokenHash: hash,
	})
	if err != nil {
		return pgtype.UUID{}, err
	}
	if n != 1 {
		return pgtype.UUID{}, application.ErrInvalidToken
	}
	return id, nil
}

func (s *Store) Verify(ctx context.Context, hash []byte) error {
	return s.transaction(ctx, func(q *dbgen.Queries) error {
		id, err := consume(ctx, q, application.VerifyEmail, hash)
		if err != nil {
			return err
		}
		return q.MarkEmailVerified(ctx, id)
	})
}

func (s *Store) Reset(ctx context.Context, hash []byte, newPasswordHash string) error {
	return s.transaction(ctx, func(q *dbgen.Queries) error {
		id, err := consume(ctx, q, application.ResetPassword, hash)
		if err != nil {
			return err
		}
		return setPassword(ctx, q, id, newPasswordHash)
	})
}

func (s *Store) ChangePassword(ctx context.Context, p identity.Principal, oldHash, newHash string) error {
	return s.transaction(ctx, func(q *dbgen.Queries) error {
		user, err := lockActor(ctx, q, p)
		if err != nil {
			return err
		}
		if user.PasswordHash != oldHash {
			return application.ErrUnauthorized
		}
		return setPassword(ctx, q, user.ID, newHash)
	})
}

func setPassword(ctx context.Context, q *dbgen.Queries, id pgtype.UUID, hash string) error {
	if err := q.SetPassword(ctx, dbgen.SetPasswordParams{ID: id, PasswordHash: hash}); err != nil {
		return err
	}
	if err := q.InvalidateReset(ctx, id); err != nil {
		return err
	}
	if err := q.CancelEmailChange(ctx, id); err != nil {
		return err
	}
	return q.RevokeSessions(ctx, dbgen.RevokeSessionsParams{UserID: id})
}
