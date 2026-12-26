package auth

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"
)

const (
	AccessTokenIssuer = "sift-api"
	AccessTokenRole   = "user"
	AccessTokenTTL    = 15 * time.Minute
	AccessTokenSkew   = 60 * time.Second
	MinJWTSigningKey  = 32
)

var (
	ErrInvalidAccessToken = errors.New("invalid access token")
	ErrJWTSigningKey      = errors.New("SIFT_JWT_SIGNING_KEY must be at least 32 bytes")
)

// AccessClaims are the verified claims of a Sift access JWT.
type AccessClaims struct {
	Issuer   string
	Subject  string
	Role     string
	IssuedAt time.Time
	Expires  time.Time
	ID       string
}

type accessHeader struct {
	Alg string `json:"alg"`
	Typ string `json:"typ,omitempty"`
}

type accessPayload struct {
	Iss  string `json:"iss"`
	Sub  string `json:"sub"`
	Role string `json:"role"`
	Iat  int64  `json:"iat"`
	Exp  int64  `json:"exp"`
	Jti  string `json:"jti"`
}

// ValidateJWTSigningKey rejects a configured key shorter than 32 bytes.
// An empty key is allowed so machine-key-only deployments keep working.
func ValidateJWTSigningKey(key string) error {
	if key == "" {
		return nil
	}
	if len(key) < MinJWTSigningKey {
		return ErrJWTSigningKey
	}
	return nil
}

// IssueAccessToken signs a 15-minute HS256 JWT for userID.
func IssueAccessToken(userID, signingKey string, now time.Time) (string, error) {
	if err := ValidateJWTSigningKey(signingKey); err != nil {
		return "", err
	}
	if signingKey == "" {
		return "", ErrJWTSigningKey
	}
	userID = strings.TrimSpace(userID)
	if userID == "" {
		return "", fmt.Errorf("user_id is required")
	}
	jti, err := randomHex(16)
	if err != nil {
		return "", err
	}
	now = now.UTC()
	return signHS256(signingKey, accessHeader{Alg: "HS256", Typ: "JWT"}, accessPayload{
		Iss:  AccessTokenIssuer,
		Sub:  userID,
		Role: AccessTokenRole,
		Iat:  now.Unix(),
		Exp:  now.Add(AccessTokenTTL).Unix(),
		Jti:  jti,
	})
}

// VerifyAccessToken checks an HS256 Sift access JWT.
func VerifyAccessToken(token, signingKey string, now time.Time) (AccessClaims, error) {
	if signingKey == "" || len(signingKey) < MinJWTSigningKey {
		return AccessClaims{}, ErrInvalidAccessToken
	}
	headerPart, payloadPart, sigPart, err := splitJWT(token)
	if err != nil {
		return AccessClaims{}, ErrInvalidAccessToken
	}

	var header accessHeader
	if err := decodeJWTJSON(headerPart, &header); err != nil {
		return AccessClaims{}, ErrInvalidAccessToken
	}
	if header.Alg != "HS256" {
		return AccessClaims{}, ErrInvalidAccessToken
	}

	sig, err := base64.RawURLEncoding.DecodeString(sigPart)
	if err != nil {
		return AccessClaims{}, ErrInvalidAccessToken
	}
	mac := hmac.New(sha256.New, []byte(signingKey))
	_, _ = mac.Write([]byte(headerPart + "." + payloadPart))
	if !hmac.Equal(mac.Sum(nil), sig) {
		return AccessClaims{}, ErrInvalidAccessToken
	}

	var payload accessPayload
	if err := decodeJWTJSON(payloadPart, &payload); err != nil {
		return AccessClaims{}, ErrInvalidAccessToken
	}
	if payload.Iss != AccessTokenIssuer || payload.Role != AccessTokenRole {
		return AccessClaims{}, ErrInvalidAccessToken
	}
	if strings.TrimSpace(payload.Sub) == "" || payload.Exp == 0 {
		return AccessClaims{}, ErrInvalidAccessToken
	}
	exp := time.Unix(payload.Exp, 0).UTC()
	if now.UTC().After(exp.Add(AccessTokenSkew)) {
		return AccessClaims{}, ErrInvalidAccessToken
	}
	return AccessClaims{
		Issuer:   payload.Iss,
		Subject:  payload.Sub,
		Role:     payload.Role,
		IssuedAt: time.Unix(payload.Iat, 0).UTC(),
		Expires:  exp,
		ID:       payload.Jti,
	}, nil
}

func signHS256(signingKey string, header, payload any) (string, error) {
	headerPart, err := encodeJWTJSON(header)
	if err != nil {
		return "", err
	}
	payloadPart, err := encodeJWTJSON(payload)
	if err != nil {
		return "", err
	}
	signingInput := headerPart + "." + payloadPart
	mac := hmac.New(sha256.New, []byte(signingKey))
	_, _ = mac.Write([]byte(signingInput))
	return signingInput + "." + base64.RawURLEncoding.EncodeToString(mac.Sum(nil)), nil
}

func splitJWT(token string) (header, payload, sig string, err error) {
	parts := strings.Split(token, ".")
	if len(parts) != 3 || parts[0] == "" || parts[1] == "" || parts[2] == "" {
		return "", "", "", ErrInvalidAccessToken
	}
	return parts[0], parts[1], parts[2], nil
}

func encodeJWTJSON(v any) (string, error) {
	raw, err := json.Marshal(v)
	if err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(raw), nil
}

func decodeJWTJSON(part string, dst any) error {
	raw, err := base64.RawURLEncoding.DecodeString(part)
	if err != nil {
		return err
	}
	return json.Unmarshal(raw, dst)
}

func randomHex(n int) (string, error) {
	buf := make([]byte, n)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	return hex.EncodeToString(buf), nil
}
