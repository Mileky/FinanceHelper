package access

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"io/fs"
	"os"
	"regexp"
	"strings"

	"github.com/golang-jwt/jwt/v5"
)

var (
	validKID   = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`)
	errPrivate = errors.New("JWT_PRIVATE_KEY_FILE must contain a PKCS#8 P-256 private key")
	errPublic  = errors.New("JWT_PUBLIC_KEYS_DIR must contain distinct PKIX P-256 keys named <kid>.pem")
)

func Load(activeKID, privateFile, publicDir, issuer, audience string) (*Signer, *Verifier, error) {
	if !validKID.MatchString(activeKID) {
		return nil, nil, errors.New("invalid JWT_ACTIVE_KID")
	}
	if strings.TrimSpace(issuer) == "" || strings.TrimSpace(audience) == "" {
		return nil, nil, errors.New("JWT issuer and audience are required")
	}
	stat, err := os.Stat(privateFile)
	if err != nil || !isKeyFile(stat) {
		return nil, nil, errPrivate
	}
	data, err := os.ReadFile(privateFile)
	if err != nil {
		return nil, nil, errPrivate
	}
	parsed, err := x509.ParsePKCS8PrivateKey(decodePEM(data, "PRIVATE KEY"))
	private, ok := parsed.(*ecdsa.PrivateKey)
	if err != nil || !ok || private.Curve != elliptic.P256() {
		return nil, nil, errPrivate
	}
	keys, err := publicKeys(publicDir)
	if err != nil {
		return nil, nil, err
	}
	active, ok := keys[activeKID]
	if !ok || !private.PublicKey.Equal(active) {
		return nil, nil, errors.New("JWT_ACTIVE_KID has no public key matching JWT_PRIVATE_KEY_FILE")
	}
	parser := jwt.NewParser(
		jwt.WithValidMethods([]string{"ES256"}), jwt.WithStrictDecoding(),
		jwt.WithIssuer(issuer), jwt.WithAudience(audience),
		jwt.WithExpirationRequired(), jwt.WithIssuedAt(),
	)
	return &Signer{key: private, kid: activeKID, issuer: issuer, audience: audience},
		&Verifier{keys: keys, parser: parser}, nil
}

func publicKeys(dir string) (map[string]*ecdsa.PublicKey, error) {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return nil, errPublic
	}
	defer func() { _ = root.Close() }()
	entries, err := fs.ReadDir(root.FS(), ".")
	if err != nil {
		return nil, errPublic
	}
	keys := make(map[string]*ecdsa.PublicKey)
	seen := make(map[string]bool)
	for _, entry := range entries {
		name := entry.Name()
		kid, ok := strings.CutSuffix(name, ".pem")
		if !ok {
			continue
		}
		stat, err := root.Stat(name)
		if err != nil || !isKeyFile(stat) || !validKID.MatchString(kid) || keys[kid] != nil {
			return nil, errPublic
		}
		data, err := root.ReadFile(name)
		if err != nil {
			return nil, errPublic
		}
		der := decodePEM(data, "PUBLIC KEY")
		parsed, err := x509.ParsePKIXPublicKey(der)
		key, ok := parsed.(*ecdsa.PublicKey)
		if err != nil || !ok || key.Curve != elliptic.P256() || seen[string(der)] {
			return nil, errPublic
		}
		keys[kid] = key
		seen[string(der)] = true
	}
	return keys, nil
}

func isKeyFile(info fs.FileInfo) bool {
	return info.Mode().IsRegular() && info.Size() > 0 && info.Size() <= 8192
}

func decodePEM(data []byte, kind string) []byte {
	data = bytes.TrimSpace(data)
	if !bytes.HasPrefix(data, []byte("-----BEGIN "+kind+"-----")) || bytes.Count(data, []byte("-----BEGIN ")) != 1 {
		return nil
	}
	block, rest := pem.Decode(data)
	if block == nil || block.Type != kind || len(block.Headers) != 0 || len(rest) != 0 {
		return nil
	}
	return block.Bytes
}
