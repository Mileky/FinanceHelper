package daily

import "context"

type confirmationKey struct{}

func WithAllocationConfirmation(ctx context.Context, token string) context.Context {
	return context.WithValue(ctx, confirmationKey{}, token)
}

func AllocationConfirmation(ctx context.Context) string {
	value, _ := ctx.Value(confirmationKey{}).(string)
	return value
}
