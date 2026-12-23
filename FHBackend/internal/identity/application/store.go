package application

import (
	"context"
	"errors"
	"regexp"
	"time"

	"FinanceHelperBackend/internal/identity"
)

var (
	ErrInvalidInput  = errors.New("invalid identity input")
	ErrCredentials   = errors.New("invalid credentials")
	ErrUnauthorized  = errors.New("session invalid or expired")
	ErrInvalidToken  = errors.New("invalid or expired one-time token")
	ErrNotFound      = errors.New("identity resource not found")
	ErrUnavailable   = errors.New("identity service unavailable")
	ErrCommitUnknown = errors.New("identity commit outcome unknown")
	ErrBusy          = errors.New("too many attempts")
	ErrConflict      = errors.New("profile revision conflict")
)

type User struct {
	ID           string
	Email        string
	PasswordHash string `json:"-"`
	Verified     bool
	Name         string
	RegionCode   string
	Timezone     string
	Revision     int64
}

type ProfilePatch struct {
	ExpectedRevision int64
	Name             *string
	RegionCode       *string
	Timezone         *string
}

type Session struct {
	ID          string
	DeviceLabel string
	CreatedAt   time.Time
	ExpiresAt   time.Time
}

const MaxSessionsPerPage = 100

type SessionCursor struct {
	CreatedAt time.Time
	ID        string
}

type SessionQuery struct {
	Limit int
	After *SessionCursor
}

var cursorUUID = regexp.MustCompile(`^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$`)

func (q SessionQuery) Valid() bool {
	if q.Limit < 1 || q.Limit > MaxSessionsPerPage {
		return false
	}
	if q.After == nil {
		return true
	}
	at := q.After.CreatedAt
	if at.IsZero() || at.Nanosecond()%1000 != 0 {
		return false
	}
	return q.After.ID != "00000000-0000-0000-0000-000000000000" && cursorUUID.MatchString(q.After.ID)
}

type SessionPage struct {
	Items []Session
	Next  *SessionCursor
}

type Tokens struct {
	SessionID    string
	AccessToken  string
	RefreshToken string
	ExpiresIn    int
}

type Purpose string

const (
	VerifyEmail   Purpose = "verify_email"
	ResetPassword Purpose = "reset_password"
	ChangeEmail   Purpose = "change_email"
)

type OneTime struct {
	Hash      []byte
	Purpose   Purpose
	ExpiresAt time.Time
}

type SignFunc func(userID, sessionID string) (string, error)

type Store interface {
	Register(ctx context.Context, email, passwordHash string, token OneTime) (bool, error)
	Issue(ctx context.Context, email string, token OneTime) (bool, error)
	Verify(ctx context.Context, hash []byte) error
	Reset(ctx context.Context, hash []byte, newPasswordHash string) error
	UserByEmail(ctx context.Context, email string) (User, error)
	UserForSession(ctx context.Context, p identity.Principal) (User, error)
	ChangePassword(ctx context.Context, p identity.Principal, oldHash, newHash string) error
	UpdateProfile(ctx context.Context, p identity.Principal, patch ProfilePatch) (User, error)
	RequestEmailChange(ctx context.Context, p identity.Principal, oldHash, newEmail string, expectedRevision int64, token OneTime) (bool, error)
	ConfirmEmailChange(ctx context.Context, p identity.Principal, hash []byte) (User, error)
	DeleteAccount(ctx context.Context, p identity.Principal, oldHash string, expectedRevision int64) error
	NewSession(ctx context.Context, user User, session Session, refreshHash []byte) error
	Rotate(ctx context.Context, oldHash, newHash []byte, extendBy time.Duration, sign SignFunc) (string, error)
	Check(ctx context.Context, p identity.Principal) error
	Sessions(ctx context.Context, p identity.Principal, query SessionQuery) (SessionPage, error)
	Revoke(ctx context.Context, p identity.Principal, sessionID string) error
	RevokeOthers(ctx context.Context, p identity.Principal) error
}
