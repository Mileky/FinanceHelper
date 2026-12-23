package access

import (
	"crypto/ecdsa"
	"errors"
	"regexp"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"FinanceHelperBackend/internal/identity"
)

const (
	tokenType     = "finance-helper-access+jwt"
	maxTokenBytes = 8192
)

var (
	errInvalid = errors.New("invalid access token")
	uuid       = regexp.MustCompile(`^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$`)
)

func validID(s string) bool {
	return s != "00000000-0000-0000-0000-000000000000" && uuid.MatchString(s)
}

type claims struct {
	jwt.RegisteredClaims
	SessionID string `json:"sid"`
}

func (c claims) Validate() error {
	if !validID(c.Subject) || !validID(c.SessionID) || len(c.Audience) != 1 ||
		c.IssuedAt == nil || c.ExpiresAt == nil || c.ExpiresAt.Sub(c.IssuedAt.Time) != identity.AccessLifetime {
		return errInvalid
	}
	return nil
}

type Signer struct {
	key                   *ecdsa.PrivateKey
	kid, issuer, audience string
}

func (s *Signer) Sign(userID, sessionID string) (string, error) {
	if !validID(userID) || !validID(sessionID) {
		return "", errInvalid
	}
	now := time.Now()
	token := jwt.NewWithClaims(jwt.SigningMethodES256, claims{
		RegisteredClaims: jwt.RegisteredClaims{
			Subject: userID, Issuer: s.issuer, Audience: jwt.ClaimStrings{s.audience},
			IssuedAt: jwt.NewNumericDate(now), ExpiresAt: jwt.NewNumericDate(now.Add(identity.AccessLifetime)),
		},
		SessionID: sessionID,
	})
	token.Header[jwt.HeaderKeyID] = s.kid
	token.Header[jwt.HeaderType] = tokenType
	return token.SignedString(s.key)
}

type Verifier struct {
	keys   map[string]*ecdsa.PublicKey
	parser *jwt.Parser
}

func (v *Verifier) Verify(raw string) (userID, sessionID string, err error) {
	if len(raw) == 0 || len(raw) > maxTokenBytes || strings.ContainsAny(raw, " \t\r\n") {
		return "", "", errInvalid
	}
	var c claims
	token, err := v.parser.ParseWithClaims(raw, &c, v.verificationKey)
	if err != nil || !token.Valid {
		return "", "", errInvalid
	}
	return c.Subject, c.SessionID, nil
}

func (v *Verifier) verificationKey(token *jwt.Token) (any, error) {
	kid, ok := token.Header[jwt.HeaderKeyID].(string)
	if !ok || len(token.Header) != 3 || token.Header[jwt.HeaderType] != tokenType || token.Method != jwt.SigningMethodES256 {
		return nil, errInvalid
	}
	key, ok := v.keys[kid]
	if !ok {
		return nil, errInvalid
	}
	return key, nil
}
