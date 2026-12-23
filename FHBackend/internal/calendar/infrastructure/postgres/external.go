package calendardb

import (
	"context"
	"errors"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/jackc/pgx/v5"

	"FinanceHelperBackend/internal/calendar/application"
	"FinanceHelperBackend/internal/calendar/domain"
	"FinanceHelperBackend/internal/calendar/infrastructure/postgres/internal/dbgen"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	financedb "FinanceHelperBackend/internal/finance/infrastructure/postgres"
	platformdb "FinanceHelperBackend/internal/platform/postgres"
)

func validSource(o application.Occurrence) bool {
	for _, id := range []string{o.ID, o.AccountID, o.DebtID, o.DebtInstallmentID, o.GoalID, o.SavingsID} {
		if id != "" && !ledger.ValidID(id) {
			return false
		}
	}
	if o.Category != nil {
		c := o.Category
		if (c.UserCategoryID == "") == (c.SystemCode == "") || c.UserCategoryID != "" && !ledger.ValidID(c.UserCategoryID) {
			return false
		}
	}
	switch o.Kind {
	case "DEBT", "GOAL", "SAVINGS":
	case "FORECAST":
		if o.ID == "" {
			return false
		}
	default:
		return false
	}
	return (o.Kind == "DEBT") == (o.DebtID != "") && (o.Kind == "DEBT") == (o.DebtInstallmentID != "") &&
		(o.Kind == "GOAL") == (o.GoalID != "") && (o.Kind == "SAVINGS") == (o.SavingsID != "") &&
		o.RecurrenceID == "" && o.RuleVersion == 0 && o.PaidAmount.IsZero() && len(o.Matches) == 0
}

func samePlan(a, b application.Occurrence) bool {
	if (a.Category == nil) != (b.Category == nil) || a.Category != nil && *a.Category != *b.Category {
		return false
	}
	return a.Kind == b.Kind && a.Direction == b.Direction && a.Name == b.Name &&
		a.DueDate == b.DueDate && a.Timezone == b.Timezone && a.AccountID == b.AccountID &&
		a.AmountMode == b.AmountMode && a.PlannedAmount == b.PlannedAmount &&
		a.DebtID == b.DebtID && a.DebtInstallmentID == b.DebtInstallmentID &&
		a.GoalID == b.GoalID && a.SavingsID == b.SavingsID
}

func (s *Store) SaveExternal(ctx context.Context, owner string, o application.Occurrence) (application.Occurrence, error) {
	var zero application.Occurrence
	at := time.Now().UTC()
	if !ledger.ValidID(owner) || !validSource(o) || !ledger.ValidDate(o.DueDate) || !o.PlannedAmount.IsPositive() ||
		strings.TrimSpace(o.Name) == "" || utf8.RuneCountInString(o.Name) > 120 {
		return zero, daily.ErrInvalid
	}
	if _, err := domain.LocalDate(at, o.Timezone); err != nil {
		return zero, daily.ErrInvalid
	}
	if o.Direction == "" {
		o.Direction = daily.Expense
	}
	if o.AmountMode == "" {
		o.AmountMode = "FIXED"
	}
	args := dbgen.SaveExternalParams{
		ID: platformdb.EntityID(o.ID), OwnerID: platformdb.EntityID(owner), Kind: o.Kind, Direction: o.Direction, Name: o.Name, Timezone: o.Timezone,
		DueDate: date(o.DueDate), AmountMode: o.AmountMode, PlannedAmount: financedb.MoneyToNumeric(o.PlannedAmount),
		AccountID: platformdb.EntityID(o.AccountID), DebtID: platformdb.EntityID(o.DebtID), InstallmentID: platformdb.EntityID(o.DebtInstallmentID),
		GoalID: platformdb.EntityID(o.GoalID), SavingsID: platformdb.EntityID(o.SavingsID),
	}
	if o.Category != nil {
		args.SystemCode = text(o.Category.SystemCode)
		args.UserCategoryID = platformdb.EntityID(o.Category.UserCategoryID)
	}
	var archived bool
	if args.AccountID.Valid {
		var err error
		archived, err = s.q.LockExternalAccount(ctx, dbgen.LockExternalAccountParams{
			OwnerID: args.OwnerID, ID: args.AccountID,
		})
		if err != nil {
			return zero, dbError(err)
		}
	}
	if !archived {
		if err := s.q.SaveExternal(ctx, args); err != nil {
			return zero, dbError(err)
		}
	}
	id, err := s.q.ExternalID(ctx, dbgen.ExternalIDParams{
		OwnerID: args.OwnerID, Kind: o.Kind, DebtID: args.DebtID, InstallmentID: args.InstallmentID,
		DueDate: args.DueDate, GoalID: args.GoalID, SavingsID: args.SavingsID, ID: args.ID,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		if archived {
			return zero, daily.ErrArchived
		}
		return zero, daily.ErrConflict
	}
	if err != nil {
		return zero, dbError(err)
	}
	stored, err := s.Read(ctx, owner, id.String(), at, false)
	if err != nil {
		return zero, err
	}
	if !samePlan(o, stored) {
		return zero, daily.ErrConflict
	}
	return stored, nil
}
