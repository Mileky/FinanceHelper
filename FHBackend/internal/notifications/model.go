package notifications

import (
	"errors"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/finance/application/daily"
)

var (
	ErrInvalid  = errors.New("invalid notification input")
	ErrNotFound = errors.New("notification resource not found")
	ErrConflict = errors.New("notification settings changed")
)

type Service struct {
	pool        *pgxpool.Pool
	defaultDays int32
}

func New(pool *pgxpool.Pool) *Service { return NewWithLeadDays(pool, 3) }

type Filter struct {
	Cursor     string
	Limit      int
	UnreadOnly bool
}

type Page = daily.Page[Notification]

type Notification struct {
	Target       string     `json:"target,omitempty"`
	TargetStatus string     `json:"target_status"`
	ID           string     `json:"id"`
	Category     string     `json:"category"`
	Kind         string     `json:"kind"`
	EntityType   string     `json:"entity_type"`
	EntityID     string     `json:"entity_id"`
	Detail       string     `json:"detail"`
	Message      string     `json:"message"`
	CreatedAt    time.Time  `json:"created_at"`
	ReadAt       *time.Time `json:"read_at"`
	ClosedAt     *time.Time `json:"closed_at"`
}

type Channel struct {
	InApp bool `json:"in_app"`
	Push  bool `json:"push"`
}

type Settings struct {
	Revision int64              `json:"revision"`
	LeadDays int32              `json:"lead_days"`
	Channels map[string]Channel `json:"channels"`
}

type Patch struct {
	ExpectedRevision int64              `json:"expected_revision"`
	LeadDays         *int32             `json:"lead_days,omitempty"`
	Channels         map[string]Channel `json:"channels,omitempty"`
}

type Device struct {
	ID        string    `json:"id"`
	Platform  string    `json:"platform"`
	CreatedAt time.Time `json:"created_at"`
}

type signal struct {
	Category, Kind, EntityType, EntityID, Detail, Text, Target string
}

func NewWithLeadDays(pool *pgxpool.Pool, days int32) *Service {
	return &Service{pool: pool, defaultDays: days}
}
