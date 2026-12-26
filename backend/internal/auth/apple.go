package auth

import (
	"context"
	"crypto"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net/http"
	"strings"
	"sync"
	"time"
)

const (
	DefaultAppleJWKSURL     = "https://appleid.apple.com/auth/keys"
	AppleIssuer             = "https://appleid.apple.com"
	DefaultAppleAudience    = "com.yobrosoft.sift"
	DefaultAppleCacheTTL    = time.Hour
	DefaultAppleMinRefresh  = time.Minute
	DefaultAppleHTTPTimeout = 5 * time.Second
	AppleTokenSkew          = 60 * time.Second
	maxAppleJWKSBytes       = 1 << 20
)

var ErrInvalidAppleToken = errors.New("invalid apple identity token")

// AppleVerifierOptions configures Apple identity-token verification.
type AppleVerifierOptions struct {
	JWKSURL            string
	Audience           string
	HTTPClient         *http.Client
	CacheTTL           time.Duration
	MinRefreshInterval time.Duration
}

// AppleVerifier fetches Apple JWKS and verifies RS256 identity tokens.
type AppleVerifier struct {
	jwksURL            string
	audience           string
	client             *http.Client
	cacheTTL           time.Duration
	minRefreshInterval time.Duration

	mu         sync.Mutex
	keys       map[string]*rsa.PublicKey
	fetchedAt  time.Time
	lastForced time.Time
}

type appleHeader struct {
	Alg string `json:"alg"`
	Kid string `json:"kid"`
}

type appleClaims struct {
	Iss string          `json:"iss"`
	Aud json.RawMessage `json:"aud"`
	Exp *float64        `json:"exp"`
	Sub string          `json:"sub"`
}

type appleJWKS struct {
	Keys []appleJWK `json:"keys"`
}

type appleJWK struct {
	Kty string `json:"kty"`
	Kid string `json:"kid"`
	N   string `json:"n"`
	E   string `json:"e"`
}

// NewAppleVerifier returns a verifier with production defaults for empty options.
func NewAppleVerifier(opts AppleVerifierOptions) *AppleVerifier {
	if opts.JWKSURL == "" {
		opts.JWKSURL = DefaultAppleJWKSURL
	}
	if opts.Audience == "" {
		opts.Audience = DefaultAppleAudience
	}
	if opts.HTTPClient == nil {
		opts.HTTPClient = &http.Client{Timeout: DefaultAppleHTTPTimeout}
	}
	if opts.CacheTTL <= 0 {
		opts.CacheTTL = DefaultAppleCacheTTL
	}
	if opts.MinRefreshInterval <= 0 {
		opts.MinRefreshInterval = DefaultAppleMinRefresh
	}
	return &AppleVerifier{
		jwksURL:            opts.JWKSURL,
		audience:           opts.Audience,
		client:             opts.HTTPClient,
		cacheTTL:           opts.CacheTTL,
		minRefreshInterval: opts.MinRefreshInterval,
		keys:               make(map[string]*rsa.PublicKey),
	}
}

// Verify checks an Apple identity token and returns its subject.
func (v *AppleVerifier) Verify(ctx context.Context, token string, now time.Time) (string, error) {
	headerPart, payloadPart, sigPart, err := splitJWT(token)
	if err != nil {
		return "", ErrInvalidAppleToken
	}

	var header appleHeader
	if err := decodeJWTJSON(headerPart, &header); err != nil {
		return "", ErrInvalidAppleToken
	}
	if header.Alg != "RS256" || strings.TrimSpace(header.Kid) == "" {
		return "", ErrInvalidAppleToken
	}

	key, err := v.keyFor(ctx, header.Kid, now)
	if err != nil {
		return "", ErrInvalidAppleToken
	}

	sig, err := base64.RawURLEncoding.DecodeString(sigPart)
	if err != nil {
		return "", ErrInvalidAppleToken
	}
	sum := sha256.Sum256([]byte(headerPart + "." + payloadPart))
	if err := rsa.VerifyPKCS1v15(key, crypto.SHA256, sum[:], sig); err != nil {
		return "", ErrInvalidAppleToken
	}

	var claims appleClaims
	if err := decodeJWTJSON(payloadPart, &claims); err != nil {
		return "", ErrInvalidAppleToken
	}
	if claims.Iss != AppleIssuer {
		return "", ErrInvalidAppleToken
	}
	if !audienceMatches(claims.Aud, v.audience) {
		return "", ErrInvalidAppleToken
	}
	if claims.Exp == nil || *claims.Exp == 0 {
		return "", ErrInvalidAppleToken
	}
	exp := time.Unix(int64(*claims.Exp), 0).UTC()
	if now.UTC().After(exp.Add(AppleTokenSkew)) {
		return "", ErrInvalidAppleToken
	}
	sub := strings.TrimSpace(claims.Sub)
	if sub == "" {
		return "", ErrInvalidAppleToken
	}
	return sub, nil
}

func (v *AppleVerifier) keyFor(ctx context.Context, kid string, now time.Time) (*rsa.PublicKey, error) {
	v.mu.Lock()
	defer v.mu.Unlock()

	now = now.UTC()
	cacheFresh := !v.fetchedAt.IsZero() && now.Before(v.fetchedAt.Add(v.cacheTTL))
	if !cacheFresh {
		if err := v.fetchLocked(ctx, now); err != nil {
			return nil, err
		}
		if key, ok := v.keys[kid]; ok {
			return key, nil
		}
		return nil, ErrInvalidAppleToken
	}
	if key, ok := v.keys[kid]; ok {
		return key, nil
	}
	if !v.lastForced.IsZero() && now.Sub(v.lastForced) < v.minRefreshInterval {
		return nil, ErrInvalidAppleToken
	}
	if err := v.fetchLocked(ctx, now); err != nil {
		return nil, err
	}
	v.lastForced = now
	if key, ok := v.keys[kid]; ok {
		return key, nil
	}
	return nil, ErrInvalidAppleToken
}

func (v *AppleVerifier) fetchLocked(ctx context.Context, now time.Time) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, v.jwksURL, nil)
	if err != nil {
		return err
	}
	resp, err := v.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("jwks status %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxAppleJWKSBytes+1))
	if err != nil {
		return err
	}
	if len(body) > maxAppleJWKSBytes {
		return errors.New("jwks body too large")
	}
	var jwks appleJWKS
	if err := json.Unmarshal(body, &jwks); err != nil {
		return err
	}
	keys := make(map[string]*rsa.PublicKey, len(jwks.Keys))
	for _, jwk := range jwks.Keys {
		if jwk.Kty != "RSA" || strings.TrimSpace(jwk.Kid) == "" {
			continue
		}
		pub, err := rsaPublicKey(jwk.N, jwk.E)
		if err != nil {
			continue
		}
		keys[jwk.Kid] = pub
	}
	v.keys = keys
	v.fetchedAt = now
	return nil
}

func rsaPublicKey(nB64, eB64 string) (*rsa.PublicKey, error) {
	nBytes, err := base64.RawURLEncoding.DecodeString(nB64)
	if err != nil {
		return nil, err
	}
	eBytes, err := base64.RawURLEncoding.DecodeString(eB64)
	if err != nil {
		return nil, err
	}
	if len(nBytes) == 0 || len(eBytes) == 0 {
		return nil, errors.New("invalid rsa jwk")
	}
	var e int
	for _, b := range eBytes {
		e = e<<8 + int(b)
	}
	if e < 2 {
		return nil, errors.New("invalid rsa exponent")
	}
	return &rsa.PublicKey{N: new(big.Int).SetBytes(nBytes), E: e}, nil
}

func audienceMatches(raw json.RawMessage, want string) bool {
	if len(raw) == 0 || want == "" {
		return false
	}
	var single string
	if err := json.Unmarshal(raw, &single); err == nil {
		return single == want
	}
	var many []string
	if err := json.Unmarshal(raw, &many); err != nil {
		return false
	}
	for _, aud := range many {
		if aud == want {
			return true
		}
	}
	return false
}
