package daily

import (
	"context"
	"time"

	"FinanceHelperBackend/internal/finance/internal/importauth"
	"FinanceHelperBackend/internal/identity"
)

func ImportSession(ports Ports, grant importauth.Grant, owner, zone string, at time.Time) (Session, error) {
	actor := identity.Principal{UserID: owner}
	if !grant.Allows(actor) {
		return Session{}, ErrUnauthorized
	}
	u, err := newSession(ports, actor, zone, at)
	if err != nil {
		return Session{}, err
	}
	u.grant = grant
	return u, nil
}

func ExecuteImport[T any](ctx context.Context, u Session, meta Metadata, scope string, payload any, fn func(context.Context, Session) (T, error)) (T, error) {
	if !u.grant.Allows(u.Actor) || u.Owner != u.Actor.UserID {
		var zero T
		return zero, ErrUnauthorized
	}
	return Execute(ctx, u, meta, "import."+u.grant.Batch()+"."+scope, payload, fn)
}

func (u Session) ImportOperation(ctx context.Context, m Metadata, in OperationInput) (Operation, error) {
	if in.Allocations != nil && len(in.Allocations) == 0 {
		return Operation{}, ErrInvalid
	}
	return ExecuteImport(ctx, u, m, "operation", in, func(ctx context.Context, command Session) (Operation, error) {
		return command.postOperation(ctx, in, "IMPORT")
	})
}

func (u Session) ImportRefund(ctx context.Context, m Metadata, purchaseID string, in RefundInput) (Operation, error) {
	if !validRefund(purchaseID, in) {
		return Operation{}, ErrInvalid
	}
	payload := struct {
		PurchaseID string
		Refund     RefundInput
	}{purchaseID, in}
	return ExecuteImport(ctx, u, m, "refund", payload, func(ctx context.Context, command Session) (Operation, error) {
		return command.refund(ctx, purchaseID, in, "IMPORT")
	})
}
