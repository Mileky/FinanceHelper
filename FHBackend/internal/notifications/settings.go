package notifications

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/notifications/internal/dbgen"
	"FinanceHelperBackend/internal/platform/postgres"
)

func defaults(days int32) Settings {
	current := Settings{Revision: 1, LeadDays: days, Channels: make(map[string]Channel)}
	for _, category := range []string{"PAYMENTS", "BUDGET", "GOALS", "DEFICIT", "FORECAST"} {
		current.Channels[category] = Channel{InApp: true}
	}
	return current
}

func (s *Service) Settings(ctx context.Context, owner string) (Settings, error) {
	return s.readSettings(ctx, dbgen.New(s.pool), postgres.EntityID(owner))
}

func (s *Service) readSettings(ctx context.Context, q *dbgen.Queries, owner pgtype.UUID) (Settings, error) {
	current := defaults(s.defaultDays)
	row, err := q.GetNotificationSettings(ctx, owner)
	if errors.Is(err, pgx.ErrNoRows) {
		return current, nil
	}
	if err != nil {
		return Settings{}, err
	}
	current.LeadDays, current.Revision = row.LeadDays, row.Revision
	if err = json.Unmarshal(row.Channels, &current.Channels); err != nil {
		return Settings{}, err
	}
	return current, nil
}

func validatePatch(p Patch) error {
	if p.ExpectedRevision < 1 || p.LeadDays == nil && len(p.Channels) == 0 || p.Channels != nil && len(p.Channels) == 0 {
		return ErrInvalid
	}
	if p.LeadDays != nil && (*p.LeadDays < 0 || *p.LeadDays > 365) {
		return ErrInvalid
	}
	allowed := defaults(0).Channels
	for category, ch := range p.Channels {
		if _, ok := allowed[category]; !ok || ch.Push && !ch.InApp {
			return ErrInvalid
		}
	}
	return nil
}

func bind(tx pgx.Tx) pgx.Tx { return tx }

func (s *Service) UpdateSettings(ctx context.Context, owner string, p Patch) (Settings, error) {
	if err := validatePatch(p); err != nil {
		return Settings{}, err
	}
	work := postgres.NewUnitOfWork[pgx.Tx, Settings](s.pool, bind)
	return work.Within(ctx, func(ctx context.Context, tx pgx.Tx) (Settings, error) {
		q := dbgen.New(tx)
		id, err := q.LockNotificationOwner(ctx, postgres.EntityID(owner))
		if errors.Is(err, pgx.ErrNoRows) {
			return Settings{}, ErrNotFound
		}
		if err != nil {
			return Settings{}, err
		}
		current, err := s.readSettings(ctx, q, id)
		if err != nil {
			return Settings{}, err
		}
		if current.Revision != p.ExpectedRevision {
			return Settings{}, ErrConflict
		}
		current.Revision++
		if p.LeadDays != nil {
			current.LeadDays = *p.LeadDays
		}
		refreshDeadlines, refreshBudgets := p.LeadDays != nil, false
		var disabled []string
		for cat, ch := range p.Channels {
			if ch.InApp && !current.Channels[cat].InApp {
				switch cat {
				case "BUDGET":
					refreshBudgets = true
				case "GOALS", "PAYMENTS", "DEFICIT", "FORECAST":
					refreshDeadlines = true
				}
			}
			current.Channels[cat] = ch
			if !ch.InApp {
				disabled = append(disabled, cat)
			}
		}
		channels, err := json.Marshal(current.Channels)
		if err != nil {
			return Settings{}, err
		}
		if err = q.SaveSettings(ctx, dbgen.SaveSettingsParams{
			OwnerID: id, Revision: current.Revision, LeadDays: current.LeadDays, Channels: channels,
		}); err != nil {
			return Settings{}, err
		}
		if len(disabled) > 0 {
			if err = q.CloseDisabled(ctx, dbgen.CloseDisabledParams{OwnerID: id, Categories: disabled}); err != nil {
				return Settings{}, err
			}
		}
		if refreshBudgets {
			if err = syncBudget(ctx, q, id, current, pgtype.UUID{}, 0); err != nil {
				return Settings{}, err
			}
		}
		if refreshDeadlines {
			owners, err := q.NotificationOwners(ctx, dbgen.NotificationOwnersParams{OwnerID: id})
			if err != nil {
				return Settings{}, err
			}
			if len(owners) > 0 {
				if err = syncDeadlines(ctx, tx, q, id, time.Time{}, current); err != nil {
					return Settings{}, err
				}
			}
		}
		return current, nil
	})
}
