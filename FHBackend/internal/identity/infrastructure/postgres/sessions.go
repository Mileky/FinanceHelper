package postgres

import (
	"bytes"
	"context"
	"errors"
	"time"

	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/identity/application"
	"FinanceHelperBackend/internal/identity/infrastructure/postgres/internal/dbgen"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"
)

func (s *Store) NewSession(ctx context.Context, user application.User, session application.Session, refreshHash []byte) error {
	return s.transaction(ctx, func(q *dbgen.Queries) error {
		id := platformdb.CanonicalUUID(user.ID)
		current, err := lockUser(ctx, q, id)
		if err != nil {
			return err
		}
		if current.PasswordHash != user.PasswordHash || current.Email != user.Email {
			return application.ErrUnauthorized
		}
		return q.CreateSession(ctx, dbgen.CreateSessionParams{
			ID: platformdb.CanonicalUUID(session.ID), UserID: id, DeviceLabel: session.DeviceLabel,
			RefreshTokenHash: refreshHash,
			ExpiresAt:        pgtype.Timestamptz{Time: session.ExpiresAt, Valid: true},
		})
	})
}

func (s *Store) Rotate(ctx context.Context, oldHash, newHash []byte, extendBy time.Duration, sign application.SignFunc) (string, error) {
	if bytes.Equal(oldHash, newHash) || extendBy.Microseconds() <= 0 {
		return "", application.ErrInvalidInput
	}
	var access string
	err := s.transaction(ctx, func(q *dbgen.Queries) error {
		row, err := q.RotateSession(ctx, dbgen.RotateSessionParams{
			NewHash: newHash, OldHash: oldHash,
			ExtendBy: pgtype.Interval{Microseconds: extendBy.Microseconds(), Valid: true},
		})
		if errors.Is(err, pgx.ErrNoRows) {
			return application.ErrUnauthorized
		}
		if err != nil {
			return err
		}
		access, err = sign(row.UserID.String(), row.ID.String())
		return err
	})
	if err != nil {
		return "", err
	}
	return access, nil
}

func (s *Store) Check(ctx context.Context, p identity.Principal) error {
	return checkSession(ctx, s.q, p)
}

func checkSession(ctx context.Context, q *dbgen.Queries, p identity.Principal) error {
	_, err := q.ActiveSession(ctx, dbgen.ActiveSessionParams{UserID: platformdb.CanonicalUUID(p.UserID), ID: platformdb.CanonicalUUID(p.SessionID)})
	if errors.Is(err, pgx.ErrNoRows) {
		return application.ErrUnauthorized
	}
	if err != nil {
		return storeFailure("check identity session", err)
	}
	return nil
}

func (s *Store) Sessions(
	ctx context.Context,
	p identity.Principal,
	query application.SessionQuery,
) (application.SessionPage, error) {
	if !query.Valid() {
		return application.SessionPage{}, application.ErrInvalidInput
	}
	params := dbgen.ListSessionsParams{
		UserID:     platformdb.CanonicalUUID(p.UserID),
		BeforeTime: pgtype.Timestamptz{InfinityModifier: pgtype.Infinity, Valid: true},
		BeforeID:   pgtype.UUID{Valid: true},
		PageSize:   int32(query.Limit),
	}
	if after := query.After; after != nil {
		params.BeforeTime = pgtype.Timestamptz{Time: after.CreatedAt, Valid: true}
		params.BeforeID = platformdb.CanonicalUUID(after.ID)
	}
	var rows []dbgen.ListSessionsRow
	opts := pgx.TxOptions{IsoLevel: pgx.RepeatableRead, AccessMode: pgx.ReadOnly}
	err := pgx.BeginTxFunc(ctx, s.pool, opts, func(tx pgx.Tx) error {
		q := s.q.WithTx(tx)
		if err := checkSession(ctx, q, p); err != nil {
			return err
		}
		var err error
		rows, err = q.ListSessions(ctx, params)
		return err
	})
	if err != nil {
		return application.SessionPage{}, storeFailure("list identity sessions", err)
	}
	var page application.SessionPage
	if len(rows) > query.Limit {
		rows = rows[:query.Limit]
		last := rows[len(rows)-1]
		page.Next = &application.SessionCursor{CreatedAt: last.CreatedAt.Time.UTC(), ID: last.ID.String()}
	}
	page.Items = make([]application.Session, len(rows))
	for i, row := range rows {
		page.Items[i] = application.Session{
			ID: row.ID.String(), DeviceLabel: row.DeviceLabel,
			CreatedAt: row.CreatedAt.Time.UTC(), ExpiresAt: row.ExpiresAt.Time.UTC(),
		}
	}
	return page, nil
}

func (s *Store) Revoke(ctx context.Context, p identity.Principal, sessionID string) error {
	return s.transaction(ctx, func(q *dbgen.Queries) error {
		user, err := lockActor(ctx, q, p)
		if err != nil {
			return err
		}
		n, err := q.RevokeSession(ctx, dbgen.RevokeSessionParams{UserID: user.ID, ID: platformdb.CanonicalUUID(sessionID)})
		if err != nil {
			return err
		}
		if n != 1 {
			return application.ErrNotFound
		}
		return nil
	})
}

func (s *Store) RevokeOthers(ctx context.Context, p identity.Principal) error {
	return s.transaction(ctx, func(q *dbgen.Queries) error {
		user, err := lockActor(ctx, q, p)
		if err != nil {
			return err
		}
		return q.RevokeSessions(ctx, dbgen.RevokeSessionsParams{UserID: user.ID, KeepID: platformdb.CanonicalUUID(p.SessionID)})
	})
}

func lockSession(ctx context.Context, q *dbgen.Queries, id, sessionID pgtype.UUID) error {
	_, err := q.LockSession(ctx, dbgen.LockSessionParams{UserID: id, ID: sessionID})
	if errors.Is(err, pgx.ErrNoRows) {
		return application.ErrUnauthorized
	}
	return err
}
