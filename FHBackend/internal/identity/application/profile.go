package application

import (
	"context"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/identity/regions"
	"FinanceHelperBackend/internal/platform/validation"
)

var zoneName = regexp.MustCompile(`^(UTC|[A-Z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)+)$`)

func location(name string) (*time.Location, error) {
	if len(name) > 128 || !zoneName.MatchString(name) {
		return nil, ErrInvalidInput
	}
	loc, err := time.LoadLocation(name)
	if err != nil {
		return nil, ErrInvalidInput
	}
	return loc, nil
}

func (u User) LocalDate(at time.Time) (string, error) {
	loc, err := location(u.Timezone)
	if err != nil {
		return "", err
	}
	return at.In(loc).Format(time.DateOnly), nil
}

func (s *Service) UpdateProfile(ctx context.Context, p identity.Principal, patch ProfilePatch) (User, error) {
	if patch.ExpectedRevision < 1 {
		return User{}, validation.Field(ErrInvalidInput, "expected_revision", validation.Positive)
	}
	if patch.Name == nil && patch.RegionCode == nil && patch.Timezone == nil {
		return User{}, validation.Field(ErrInvalidInput, "profile", validation.Required)
	}
	if patch.Name != nil {
		name := *patch.Name
		if !utf8.ValidString(name) || utf8.RuneCountInString(name) > 100 || strings.IndexFunc(name, unicode.IsControl) >= 0 {
			return User{}, validation.Field(ErrInvalidInput, "name", validation.Invalid)
		}
		name = strings.TrimSpace(name)
		patch.Name = &name
	}
	if patch.RegionCode != nil && !regions.Valid(*patch.RegionCode) {
		return User{}, validation.Field(ErrInvalidInput, "region_code", validation.Invalid)
	}
	if patch.Timezone != nil {
		if _, err := location(*patch.Timezone); err != nil {
			return User{}, validation.Field(err, "timezone", validation.Invalid)
		}
	}
	return profileResult(s.store.UpdateProfile(ctx, p, patch))
}

func (s *Service) RequestEmailChange(ctx context.Context, p identity.Principal, currentPassword, newEmail string, expectedRevision int64) error {
	if expectedRevision < 1 {
		return validation.Field(ErrInvalidInput, "expected_revision", validation.Positive)
	}
	address, err := normalizeEmail(newEmail)
	if err != nil {
		return validation.Field(err, "new_email", validation.InvalidFormat)
	}
	hash, err := s.currentHash(ctx, p, currentPassword)
	if err != nil {
		return err
	}
	secret, token := oneTime(ChangeEmail)
	issued, err := s.store.RequestEmailChange(ctx, p, hash, address, expectedRevision, token)
	if err != nil || !issued {
		return storeError(err)
	}
	s.mail.Enqueue(address, ChangeEmail, secret, token.ExpiresAt)
	return nil
}

func (s *Service) ConfirmEmailChange(ctx context.Context, p identity.Principal, token string) (User, error) {
	digest, ok := secretHash(token)
	if !ok {
		return User{}, ErrInvalidToken
	}
	return profileResult(s.store.ConfirmEmailChange(ctx, p, digest))
}

func (s *Service) DeleteAccount(ctx context.Context, p identity.Principal, currentPassword string, confirm bool, expectedRevision int64) error {
	if !confirm {
		return validation.Field(ErrInvalidInput, "confirm", validation.Required)
	}
	if expectedRevision < 1 {
		return validation.Field(ErrInvalidInput, "expected_revision", validation.Positive)
	}
	hash, err := s.currentHash(ctx, p, currentPassword)
	if err != nil {
		return err
	}
	return storeError(s.store.DeleteAccount(ctx, p, hash, expectedRevision))
}
