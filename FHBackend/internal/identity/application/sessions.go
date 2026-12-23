package application

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

const sessionLifetime = 30 * 24 * time.Hour

func newSecret() (string, []byte) {
	var raw [32]byte
	rand.Read(raw[:])
	digest := sha256.Sum256(raw[:])
	return base64.RawURLEncoding.EncodeToString(raw[:]), digest[:]
}

func secretHash(secret string) ([]byte, bool) {
	if len(secret) != base64.RawURLEncoding.EncodedLen(32) {
		return nil, false
	}
	raw, err := base64.RawURLEncoding.Strict().DecodeString(secret)
	if err != nil || len(raw) != 32 {
		return nil, false
	}
	digest := sha256.Sum256(raw)
	return digest[:], true
}

func sessionID() string {
	var b [16]byte
	rand.Read(b[:])
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[:4], b[4:6], b[6:8], b[8:10], b[10:])
}

func (s *Service) Login(ctx context.Context, email, password, deviceLabel string) (Tokens, error) {
	address, err := normalizeEmail(email)
	if err != nil {
		return Tokens{}, err
	}
	if !utf8.ValidString(deviceLabel) || utf8.RuneCountInString(deviceLabel) > 100 || strings.IndexFunc(deviceLabel, unicode.IsControl) >= 0 {
		return Tokens{}, validation.Field(ErrInvalidInput, "device_label", validation.Invalid)
	}
	label := strings.TrimSpace(deviceLabel)
	user, err := s.store.UserByEmail(ctx, address)
	if err != nil && !errors.Is(err, ErrNotFound) {
		return Tokens{}, storeError(err)
	}
	ok, err := s.passwords.Match(ctx, password, user.PasswordHash)
	if err != nil {
		return Tokens{}, err
	}
	if !ok || !user.Verified {
		return Tokens{}, ErrCredentials
	}
	session := Session{ID: sessionID(), DeviceLabel: label, ExpiresAt: time.Now().UTC().Add(sessionLifetime)}
	access, err := s.signer.Sign(user.ID, session.ID)
	if err != nil {
		return Tokens{}, ErrUnavailable
	}
	refresh, hash := newSecret()
	if err := s.store.NewSession(ctx, user, session, hash); err != nil {
		return Tokens{}, storeError(err)
	}
	return pair(access, refresh, session.ID), nil
}

func (s *Service) Refresh(ctx context.Context, token string) (Tokens, error) {
	oldHash, ok := secretHash(token)
	if !ok {
		return Tokens{}, ErrUnauthorized
	}
	refresh, newHash := newSecret()
	var id string
	access, err := s.store.Rotate(ctx, oldHash, newHash, sessionLifetime, func(owner, session string) (string, error) {
		id = session
		return s.signer.Sign(owner, session)
	})
	if err != nil {
		return Tokens{}, storeError(err)
	}
	return pair(access, refresh, id), nil
}

func pair(access, refresh, session string) Tokens {
	return Tokens{SessionID: session, AccessToken: access, RefreshToken: refresh, ExpiresIn: int(identity.AccessLifetime / time.Second)}
}

func (s *Service) Authenticate(ctx context.Context, userID, sessionID string) (identity.Principal, error) {
	p := identity.Principal{UserID: userID, SessionID: sessionID, Role: "user"}
	if err := s.Check(ctx, p); err != nil {
		return identity.Principal{}, err
	}
	return p, nil
}

func (s *Service) Check(ctx context.Context, p identity.Principal) error {
	return storeError(s.store.Check(ctx, p))
}

func (s *Service) Logout(ctx context.Context, p identity.Principal) error {
	return s.Revoke(ctx, p, p.SessionID)
}

func (s *Service) Sessions(ctx context.Context, p identity.Principal, query SessionQuery) (SessionPage, error) {
	page, err := s.store.Sessions(ctx, p, query)
	return page, storeError(err)
}

func (s *Service) Revoke(ctx context.Context, p identity.Principal, sessionID string) error {
	return storeError(s.store.Revoke(ctx, p, sessionID))
}

func (s *Service) RevokeOthers(ctx context.Context, p identity.Principal) error {
	return storeError(s.store.RevokeOthers(ctx, p))
}
