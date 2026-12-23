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
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"
)

func optionalText(value *string) pgtype.Text {
	if value == nil {
		return pgtype.Text{}
	}
	return pgtype.Text{String: *value, Valid: true}
}

func (s *Store) UpdateProfile(ctx context.Context, p identity.Principal, patch application.ProfilePatch) (application.User, error) {
	var updated dbgen.User
	err := s.transaction(ctx, func(q *dbgen.Queries) error {
		user, err := lockActor(ctx, q, p)
		if err != nil {
			return err
		}
		updated, err = q.UpdateProfile(ctx, dbgen.UpdateProfileParams{
			UserID: user.ID, ExpectedRevision: patch.ExpectedRevision,
			Name: optionalText(patch.Name), Region: optionalText(patch.RegionCode), Zone: optionalText(patch.Timezone),
		})
		if errors.Is(err, pgx.ErrNoRows) {
			return application.ErrConflict
		}
		return err
	})
	if err != nil {
		return application.User{}, err
	}
	return profile(updated), nil
}

func (s *Store) RequestEmailChange(
	ctx context.Context,
	p identity.Principal,
	oldHash, newEmail string,
	expectedRevision int64,
	token application.OneTime,
) (bool, error) {
	if token.Purpose != application.ChangeEmail {
		return false, application.ErrInvalidInput
	}
	var issued bool
	err := s.transaction(ctx, func(q *dbgen.Queries) error {
		user, err := lockActor(ctx, q, p)
		if err != nil {
			return err
		}
		if user.PasswordHash != oldHash {
			return application.ErrUnauthorized
		}
		if user.Version != expectedRevision {
			return application.ErrConflict
		}
		if err := q.CancelEmailChange(ctx, user.ID); err != nil {
			return err
		}
		n, err := q.ProposeEmailChange(ctx, dbgen.ProposeEmailChangeParams{
			UserID: user.ID, NewEmail: newEmail, TokenHash: token.Hash,
			ExpiresAt: pgtype.Timestamptz{Time: token.ExpiresAt, Valid: true},
		})
		issued = n == 1
		return err
	})
	return issued && err == nil, err
}

func (s *Store) ConfirmEmailChange(ctx context.Context, p identity.Principal, hash []byte) (application.User, error) {
	var updated dbgen.User
	err := s.write(ctx, func(tx pgx.Tx) error {
		q := s.q.WithTx(tx)
		user, err := lockActor(ctx, q, p)
		if err != nil {
			return err
		}
		address, err := q.ConsumeEmailChange(ctx, dbgen.ConsumeEmailChangeParams{UserID: user.ID, TokenHash: hash})
		if errors.Is(err, pgx.ErrNoRows) {
			return application.ErrInvalidToken
		}
		if err != nil {
			return err
		}

		err = pgx.BeginFunc(ctx, tx, func(savepoint pgx.Tx) error {
			var updateErr error
			updated, updateErr = q.WithTx(savepoint).SetVerifiedEmail(ctx, dbgen.SetVerifiedEmailParams{
				ID: user.ID, Email: address,
			})
			return updateErr
		})
		if conflict, ok := errors.AsType[*pgconn.PgError](err); ok && conflict.Code == "23505" && conflict.ConstraintName == "users_email_key" {
			return nil
		}
		if err != nil {
			return err
		}
		if err := q.InvalidateReset(ctx, user.ID); err != nil {
			return err
		}
		return q.RevokeSessions(ctx, dbgen.RevokeSessionsParams{UserID: user.ID, KeepID: platformdb.CanonicalUUID(p.SessionID)})
	})
	if err != nil {
		return application.User{}, fmt.Errorf("confirm email change: %w", err)
	}
	if !updated.ID.Valid {
		return application.User{}, application.ErrInvalidToken
	}
	return profile(updated), nil
}

func (s *Store) DeleteAccount(ctx context.Context, p identity.Principal, oldHash string, expectedRevision int64) error {
	return s.transaction(ctx, func(q *dbgen.Queries) error {
		user, err := lockActor(ctx, q, p)
		if err != nil {
			return err
		}
		if user.PasswordHash != oldHash {
			return application.ErrUnauthorized
		}
		n, err := q.DeleteAccount(ctx, dbgen.DeleteAccountParams{ID: user.ID, Version: expectedRevision})
		if err != nil {
			return err
		}
		if n != 1 {
			return application.ErrConflict
		}
		return nil
	})
}

func (s *Store) IdentityDataPresent(ctx context.Context, userID string) (bool, error) {
	id := platformdb.CanonicalUUID(userID)
	if !id.Valid || id.Bytes == [16]byte{} {
		return false, application.ErrInvalidInput
	}
	present, err := s.q.IdentityDataPresent(ctx, id)
	if err != nil {
		return false, storeFailure("check identity data", err)
	}
	return present, nil
}
