package application

import (
	"context"
	"errors"
	"net/mail"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

type Passwords interface {
	Hash(ctx context.Context, password string) (string, error)
	Match(ctx context.Context, password, hash string) (bool, error)
}

type Signer interface {
	Sign(userID, sessionID string) (string, error)
}

type Mailer interface {
	Enqueue(email string, purpose Purpose, token string, expiresAt time.Time)
}

type Service struct {
	store     Store
	passwords Passwords
	signer    Signer
	mail      Mailer
}

func New(store Store, passwords Passwords, signer Signer, mail Mailer) *Service {
	return &Service{store: store, passwords: passwords, signer: signer, mail: mail}
}

func normalizeEmail(raw string) (string, error) {
	address := strings.ToLower(strings.TrimSpace(raw))
	if !utf8.ValidString(raw) || len(address) > 254 || strings.IndexFunc(raw, unicode.IsControl) >= 0 {
		return "", validation.Field(ErrInvalidInput, "email", validation.InvalidFormat)
	}
	parsed, err := mail.ParseAddress(address)
	if err != nil || parsed.Name != "" || parsed.Address != address {
		return "", validation.Field(ErrInvalidInput, "email", validation.InvalidFormat)
	}
	return address, nil
}

func (s *Service) newPassword(ctx context.Context, password string) (string, error) {
	n := utf8.RuneCountInString(password)
	if !utf8.ValidString(password) || n < 15 || n > 128 || strings.TrimSpace(password) == "" {
		return "", validation.Field(ErrInvalidInput, "new_password", validation.Invalid)
	}
	return s.passwords.Hash(ctx, password)
}

func (s *Service) Register(ctx context.Context, email, password string) error {
	address, err := normalizeEmail(email)
	if err != nil {
		return err
	}
	hash, err := s.newPassword(ctx, password)
	if errors.Is(err, ErrInvalidInput) {
		return validation.Field(err, "password", validation.Invalid)
	}
	if err != nil {
		return err
	}
	secret, token := oneTime(VerifyEmail)
	created, err := s.store.Register(ctx, address, hash, token)
	if err != nil || !created {
		return storeError(err)
	}
	s.mail.Enqueue(address, VerifyEmail, secret, token.ExpiresAt)
	return nil
}

func (s *Service) ResendVerification(ctx context.Context, email string) error {
	return s.issue(ctx, email, VerifyEmail)
}

func (s *Service) ForgotPassword(ctx context.Context, email string) error {
	return s.issue(ctx, email, ResetPassword)
}

func (s *Service) issue(ctx context.Context, email string, purpose Purpose) error {
	address, err := normalizeEmail(email)
	if err != nil {
		return err
	}
	secret, token := oneTime(purpose)
	issued, err := s.store.Issue(ctx, address, token)
	if err != nil || !issued {
		return storeError(err)
	}
	s.mail.Enqueue(address, purpose, secret, token.ExpiresAt)
	return nil
}

func oneTime(purpose Purpose) (string, OneTime) {
	ttl := 24 * time.Hour
	if purpose == ResetPassword {
		ttl = 30 * time.Minute
	}
	secret, hash := newSecret()
	return secret, OneTime{Hash: hash, Purpose: purpose, ExpiresAt: time.Now().UTC().Add(ttl)}
}

func (s *Service) VerifyEmail(ctx context.Context, token string) error {
	hash, ok := secretHash(token)
	if !ok {
		return ErrInvalidToken
	}
	return storeError(s.store.Verify(ctx, hash))
}

func (s *Service) ResetPassword(ctx context.Context, token, newPassword string) error {
	digest, ok := secretHash(token)
	if !ok {
		return ErrInvalidToken
	}
	hash, err := s.newPassword(ctx, newPassword)
	if err != nil {
		return err
	}
	return storeError(s.store.Reset(ctx, digest, hash))
}

func (s *Service) currentHash(ctx context.Context, p identity.Principal, currentPassword string) (string, error) {
	u, err := s.store.UserForSession(ctx, p)
	if err != nil {
		return "", storeError(err)
	}
	ok, err := s.passwords.Match(ctx, currentPassword, u.PasswordHash)
	if err != nil {
		return "", err
	}
	if !ok {
		return "", ErrCredentials
	}
	return u.PasswordHash, nil
}

func (s *Service) ChangePassword(ctx context.Context, p identity.Principal, currentPassword, newPassword string) error {
	oldHash, err := s.currentHash(ctx, p, currentPassword)
	if err != nil {
		return err
	}
	hash, err := s.newPassword(ctx, newPassword)
	if err != nil {
		return err
	}
	return storeError(s.store.ChangePassword(ctx, p, oldHash, hash))
}

func (s *Service) Me(ctx context.Context, p identity.Principal) (User, error) {
	return profileResult(s.store.UserForSession(ctx, p))
}

func profileResult(u User, err error) (User, error) {
	if err != nil {
		return User{}, storeError(err)
	}
	u.PasswordHash = ""
	return u, nil
}

func storeError(err error) error {
	if err == nil {
		return nil
	}
	for _, target := range []error{ErrCommitUnknown, context.DeadlineExceeded, ErrInvalidInput, ErrCredentials, ErrUnauthorized, ErrInvalidToken, ErrNotFound, ErrBusy, ErrConflict} {
		if errors.Is(err, target) {
			return target
		}
	}
	return ErrUnavailable
}
