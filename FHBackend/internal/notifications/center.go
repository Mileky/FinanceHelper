package notifications

import (
	"context"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"FinanceHelperBackend/internal/notifications/internal/dbgen"
	"FinanceHelperBackend/internal/platform/postgres"
	"FinanceHelperBackend/internal/platform/validation"
)

func timestamp(t time.Time) pgtype.Timestamptz {
	return pgtype.Timestamptz{Time: t.UTC(), Valid: !t.IsZero()}
}

func optional(t pgtype.Timestamptz) *time.Time {
	if !t.Valid {
		return nil
	}
	utc := t.Time.UTC()
	return &utc
}

func present(row dbgen.GetNotificationRow) Notification {
	n := row.InAppNotification
	if row.TargetStatus != "AVAILABLE" {
		n.Target = ""
	}
	return Notification{
		TargetStatus: row.TargetStatus,
		ID:           n.ID.String(), Category: n.Category, Kind: n.Kind,
		EntityType: n.EntityType, EntityID: n.EntityID.String(), Detail: n.Detail,
		Target: n.Target, Message: n.Message, CreatedAt: n.CreatedAt.Time.UTC(), ReadAt: optional(n.ReadAt), ClosedAt: optional(n.ClosedAt),
	}
}

func single(n dbgen.GetNotificationRow, err error) (Notification, error) {
	if errors.Is(err, pgx.ErrNoRows) {
		return Notification{}, ErrNotFound
	}
	if err != nil {
		return Notification{}, err
	}
	return present(n), nil
}

func (s *Service) Get(ctx context.Context, owner, id string) (Notification, error) {
	return single(dbgen.New(s.pool).GetNotification(ctx, dbgen.GetNotificationParams{OwnerID: postgres.EntityID(owner), ID: postgres.EntityID(id)}))
}

func (s *Service) MarkRead(ctx context.Context, owner, id string) (Notification, error) {
	row, err := dbgen.New(s.pool).MarkRead(ctx, dbgen.MarkReadParams{OwnerID: postgres.EntityID(owner), ID: postgres.EntityID(id)})
	return single(dbgen.GetNotificationRow(row), err)
}

func (s *Service) UnreadCount(ctx context.Context, owner string) (int64, error) {
	return dbgen.New(s.pool).UnreadCount(ctx, postgres.EntityID(owner))
}

func (s *Service) List(ctx context.Context, owner string, f Filter) (Page, error) {
	if f.Limit < 1 || f.Limit > 100 {
		return Page{}, validation.Field(ErrInvalid, "limit", validation.OutOfRange)
	}
	q := dbgen.New(s.pool)
	args := dbgen.ListNotificationsParams{OwnerID: postgres.EntityID(owner), UnreadOnly: f.UnreadOnly, MaxRows: int32(f.Limit + 1)}
	if f.Cursor != "" {
		anchor, err := q.GetNotification(ctx, dbgen.GetNotificationParams{OwnerID: args.OwnerID, ID: postgres.EntityID(f.Cursor)})
		if errors.Is(err, pgx.ErrNoRows) {
			return Page{}, validation.Field(ErrInvalid, "cursor", validation.Invalid)
		}
		if err != nil {
			return Page{}, err
		}
		args.BeforeAt, args.BeforeID = anchor.InAppNotification.CreatedAt, anchor.InAppNotification.ID
	}
	rows, err := q.ListNotifications(ctx, args)
	if err != nil {
		return Page{}, err
	}
	page := Page{Items: make([]Notification, 0, min(f.Limit, len(rows)))}
	if len(rows) > f.Limit {
		rows = rows[:f.Limit]
		page.Pagination.HasMore = true
		page.Pagination.NextCursor = rows[len(rows)-1].InAppNotification.ID.String()
	}
	for _, n := range rows {
		page.Items = append(page.Items, present(dbgen.GetNotificationRow(n)))
	}
	return page, nil
}
