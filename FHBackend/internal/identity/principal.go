package identity

import "time"

const AccessLifetime = 15 * time.Minute

type Principal struct {
	UserID    string
	SessionID string
	Role      string
}
