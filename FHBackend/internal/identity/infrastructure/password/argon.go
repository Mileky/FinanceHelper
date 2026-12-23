package password

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"fmt"
	"strings"

	"golang.org/x/crypto/argon2"

	"FinanceHelperBackend/internal/identity/application"
)

const (
	memoryKiB  = 19 * 1024
	iterations = 2
	threads    = 1
	saltBytes  = 16
	keyBytes   = 32
)

var profile = fmt.Sprintf("$argon2id$v=%d$m=%d,t=%d,p=%d$", argon2.Version, memoryKiB, iterations, threads)

type Hasher struct {
	slots chan struct{}
}

func New() *Hasher {
	return &Hasher{slots: make(chan struct{}, 2)}
}

func (h *Hasher) derive(ctx context.Context, password string, salt []byte) ([]byte, error) {
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	select {
	case h.slots <- struct{}{}:
		defer func() { <-h.slots }()
	default:
		return nil, application.ErrBusy
	}
	hash := argon2.IDKey([]byte(password), salt, iterations, memoryKiB, threads, keyBytes)
	return hash, ctx.Err()
}

func (h *Hasher) Hash(ctx context.Context, password string) (string, error) {
	var salt [saltBytes]byte
	rand.Read(salt[:])
	hash, err := h.derive(ctx, password, salt[:])
	if err != nil {
		return "", err
	}
	return profile + base64.RawStdEncoding.EncodeToString(salt[:]) + "$" + base64.RawStdEncoding.EncodeToString(hash), nil
}

func (h *Hasher) Match(ctx context.Context, password, encoded string) (bool, error) {
	salt, want := make([]byte, saltBytes), make([]byte, keyBytes)
	if encoded != "" {
		data, ok := strings.CutPrefix(encoded, profile)
		if !ok {
			return false, application.ErrUnavailable
		}
		s, k, ok := strings.Cut(data, "$")
		b64 := base64.RawStdEncoding.Strict()
		if !ok || len(s) != b64.EncodedLen(saltBytes) || len(k) != b64.EncodedLen(keyBytes) {
			return false, application.ErrUnavailable
		}
		var err error
		salt, err = b64.DecodeString(s)
		if err != nil || len(salt) != saltBytes {
			return false, application.ErrUnavailable
		}
		want, err = b64.DecodeString(k)
		if err != nil || len(want) != keyBytes {
			return false, application.ErrUnavailable
		}
	}
	got, err := h.derive(ctx, password, salt)
	if err != nil {
		return false, err
	}
	return subtle.ConstantTimeCompare(got, want) == 1 && encoded != "", nil
}
