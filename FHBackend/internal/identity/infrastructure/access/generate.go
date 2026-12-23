package access

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"os"
	"path/filepath"
	"strings"
)

func Generate(dir, kid string) error {
	if strings.TrimSpace(dir) == "" || !validKID.MatchString(kid) {
		return errors.New("invalid key directory or key ID")
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return errors.New("cannot create key directory")
	}
	info, err := os.Lstat(dir)
	if err != nil || !info.IsDir() || info.Mode().Perm() != 0700 {
		return errors.New("key directory must be a directory with mode 0700")
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return errors.New("cannot open key directory")
	}
	defer func() { _ = root.Close() }()
	if err := root.Mkdir("public", 0700); err != nil && !errors.Is(err, os.ErrExist) {
		return errors.New("cannot create public key directory")
	}
	info, err = root.Lstat("public")
	if err != nil || !info.IsDir() || info.Mode().Perm() != 0700 {
		return errors.New("public key directory must be a directory with mode 0700")
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return errors.New("cannot generate key")
	}
	private, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		return errors.New("cannot encode private key")
	}
	public, err := x509.MarshalPKIXPublicKey(&key.PublicKey)
	if err != nil {
		return errors.New("cannot encode public key")
	}
	name := kid + ".pem"
	if err := writeNew(root, name, "PRIVATE KEY", private); err != nil {
		return err
	}
	if err := writeNew(root, filepath.Join("public", name), "PUBLIC KEY", public); err != nil {
		if removeErr := root.Remove(name); removeErr != nil {
			return errors.New("generation incomplete, check private key directory")
		}
		return err
	}
	return nil
}

func writeNew(root *os.Root, name, kind string, der []byte) error {
	f, err := root.OpenFile(name, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return errors.New("cannot create key file, check permissions or choose a new key ID")
	}
	writeErr := pem.Encode(f, &pem.Block{Type: kind, Bytes: der})
	closeErr := f.Close()
	if writeErr != nil || closeErr != nil {
		_ = root.Remove(name)
		return errors.New("cannot write key file")
	}
	return nil
}
