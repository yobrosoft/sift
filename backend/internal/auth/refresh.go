package auth

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"time"
)

const (
	RefreshTokenBytes = 32
	RefreshTokenTTL   = 30 * 24 * time.Hour
)

// NewRefreshToken returns a 32-byte opaque token and its SHA-256 lowercase hex hash.
func NewRefreshToken() (plain, hash string, err error) {
	buf := make([]byte, RefreshTokenBytes)
	if _, err := rand.Read(buf); err != nil {
		return "", "", err
	}
	plain = base64.RawURLEncoding.EncodeToString(buf)
	return plain, HashRefreshToken(plain), nil
}

// HashRefreshToken returns the SHA-256 lowercase hex digest of a refresh token.
func HashRefreshToken(plain string) string {
	sum := sha256.Sum256([]byte(plain))
	return hex.EncodeToString(sum[:])
}

// NewFamilyID returns a crypto-random session family identifier.
func NewFamilyID() (string, error) {
	return randomHex(16)
}
