package auth

import (
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"math/big"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type mockAppleJWKS struct {
	mu      sync.Mutex
	keys    map[string]*rsa.PrivateKey
	fetches atomic.Int32
	server  *httptest.Server
}

func newMockAppleJWKS(t *testing.T, kid string, key *rsa.PrivateKey) *mockAppleJWKS {
	t.Helper()
	m := &mockAppleJWKS{keys: map[string]*rsa.PrivateKey{kid: key}}
	m.server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		m.fetches.Add(1)
		m.mu.Lock()
		defer m.mu.Unlock()
		type jwk struct {
			Kty string `json:"kty"`
			Kid string `json:"kid"`
			N   string `json:"n"`
			E   string `json:"e"`
		}
		out := struct {
			Keys []jwk `json:"keys"`
		}{}
		for id, priv := range m.keys {
			pub := priv.PublicKey
			out.Keys = append(out.Keys, jwk{
				Kty: "RSA",
				Kid: id,
				N:   base64.RawURLEncoding.EncodeToString(pub.N.Bytes()),
				E:   base64.RawURLEncoding.EncodeToString(big.NewInt(int64(pub.E)).Bytes()),
			})
		}
		_ = json.NewEncoder(w).Encode(out)
	}))
	t.Cleanup(m.server.Close)
	return m
}

func (m *mockAppleJWKS) rotate(kid string, key *rsa.PrivateKey) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.keys = map[string]*rsa.PrivateKey{kid: key}
}

func mustRSAKey(t *testing.T) *rsa.PrivateKey {
	t.Helper()
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	return key
}

func signAppleToken(t *testing.T, key *rsa.PrivateKey, kid string, claims map[string]any) string {
	t.Helper()
	return signAppleTokenAlg(t, key, "RS256", kid, claims)
}

func signAppleTokenAlg(t *testing.T, key *rsa.PrivateKey, alg, kid string, claims map[string]any) string {
	t.Helper()
	header := map[string]any{"alg": alg, "kid": kid}
	hb, err := json.Marshal(header)
	if err != nil {
		t.Fatal(err)
	}
	pb, err := json.Marshal(claims)
	if err != nil {
		t.Fatal(err)
	}
	headerPart := base64.RawURLEncoding.EncodeToString(hb)
	payloadPart := base64.RawURLEncoding.EncodeToString(pb)
	signingInput := headerPart + "." + payloadPart
	if alg == "none" {
		return signingInput + ".e30"
	}
	sum := sha256.Sum256([]byte(signingInput))
	sig, err := rsa.SignPKCS1v15(rand.Reader, key, crypto.SHA256, sum[:])
	if err != nil {
		t.Fatal(err)
	}
	return signingInput + "." + base64.RawURLEncoding.EncodeToString(sig)
}

func validAppleClaims(now time.Time, sub string) map[string]any {
	return map[string]any{
		"iss": AppleIssuer,
		"aud": DefaultAppleAudience,
		"exp": now.Add(time.Hour).Unix(),
		"sub": sub,
	}
}

func TestAppleVerifierAcceptsValidToken(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)
	key := mustRSAKey(t)
	jwks := newMockAppleJWKS(t, "kid-1", key)
	verifier := NewAppleVerifier(AppleVerifierOptions{
		JWKSURL:    jwks.server.URL,
		HTTPClient: jwks.server.Client(),
	})

	token := signAppleToken(t, key, "kid-1", validAppleClaims(now, "001234.abcd"))
	sub, err := verifier.Verify(t.Context(), token, now)
	if err != nil {
		t.Fatal(err)
	}
	if sub != "001234.abcd" {
		t.Fatalf("sub = %q", sub)
	}
}

func TestAppleVerifierRejectsInvalidTokens(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)
	key := mustRSAKey(t)
	other := mustRSAKey(t)
	jwks := newMockAppleJWKS(t, "kid-1", key)
	verifier := NewAppleVerifier(AppleVerifierOptions{
		JWKSURL:    jwks.server.URL,
		HTTPClient: jwks.server.Client(),
	})

	wrongAud := validAppleClaims(now, "001234.abcd")
	wrongAud["aud"] = "com.other.app"
	wrongIss := validAppleClaims(now, "001234.abcd")
	wrongIss["iss"] = "https://example.com"
	expired := validAppleClaims(now, "001234.abcd")
	expired["exp"] = now.Add(-2 * time.Minute).Unix()
	missingExp := validAppleClaims(now, "001234.abcd")
	delete(missingExp, "exp")
	emptySub := validAppleClaims(now, "")

	valid := signAppleToken(t, key, "kid-1", validAppleClaims(now, "001234.abcd"))
	tampered := tamperAppleSignature(valid)

	cases := []string{
		signAppleToken(t, key, "kid-1", wrongAud),
		signAppleToken(t, key, "kid-1", wrongIss),
		signAppleTokenAlg(t, key, "none", "kid-1", validAppleClaims(now, "001234.abcd")),
		signAppleTokenAlg(t, key, "HS256", "kid-1", validAppleClaims(now, "001234.abcd")),
		signAppleToken(t, key, "kid-1", expired),
		signAppleToken(t, key, "kid-1", missingExp),
		signAppleToken(t, key, "kid-1", emptySub),
		signAppleToken(t, other, "kid-1", validAppleClaims(now, "001234.abcd")),
		signAppleToken(t, key, "unknown-kid", validAppleClaims(now, "001234.abcd")),
		tampered,
	}
	for i, token := range cases {
		if _, err := verifier.Verify(t.Context(), token, now); err == nil {
			t.Fatalf("case %d: expected rejection", i)
		}
	}
}

func TestAppleVerifierAcceptsArrayAudience(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)
	key := mustRSAKey(t)
	jwks := newMockAppleJWKS(t, "kid-1", key)
	verifier := NewAppleVerifier(AppleVerifierOptions{
		JWKSURL:    jwks.server.URL,
		HTTPClient: jwks.server.Client(),
	})
	claims := validAppleClaims(now, "001234.abcd")
	claims["aud"] = []string{"com.other.app", DefaultAppleAudience}
	token := signAppleToken(t, key, "kid-1", claims)
	if _, err := verifier.Verify(t.Context(), token, now); err != nil {
		t.Fatal(err)
	}
}

func TestAppleVerifierKeyRotationAndRateLimit(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)
	key1 := mustRSAKey(t)
	key2 := mustRSAKey(t)
	jwks := newMockAppleJWKS(t, "kid-1", key1)
	verifier := NewAppleVerifier(AppleVerifierOptions{
		JWKSURL:            jwks.server.URL,
		HTTPClient:         jwks.server.Client(),
		CacheTTL:           time.Hour,
		MinRefreshInterval: time.Hour,
	})

	token1 := signAppleToken(t, key1, "kid-1", validAppleClaims(now, "001234.abcd"))
	if _, err := verifier.Verify(t.Context(), token1, now); err != nil {
		t.Fatal(err)
	}
	if jwks.fetches.Load() != 1 {
		t.Fatalf("fetches = %d, want 1", jwks.fetches.Load())
	}

	jwks.rotate("kid-2", key2)
	token2 := signAppleToken(t, key2, "kid-2", validAppleClaims(now, "001234.abcd"))
	if _, err := verifier.Verify(t.Context(), token2, now); err != nil {
		t.Fatal(err)
	}
	if jwks.fetches.Load() != 2 {
		t.Fatalf("fetches after rotation = %d, want 2", jwks.fetches.Load())
	}

	unknown := signAppleToken(t, key2, "kid-missing", validAppleClaims(now, "001234.abcd"))
	for i := 0; i < 5; i++ {
		if _, err := verifier.Verify(t.Context(), unknown, now); err == nil {
			t.Fatal("expected unknown kid rejection")
		}
	}
	if jwks.fetches.Load() != 2 {
		t.Fatalf("fetches after rate-limited unknown kid = %d, want 2", jwks.fetches.Load())
	}
}

// tamperAppleSignature flips a signature character that carries a full 6 data
// bits. Rewriting only the final base64 character can leave the decoded RSA
// signature unchanged because those trailing bits are unused padding.
func tamperAppleSignature(token string) string {
	sig := strings.LastIndex(token, ".") + 1
	repl := byte('A')
	if token[sig] == 'A' {
		repl = 'B'
	}
	return token[:sig] + string(repl) + token[sig+1:]
}
