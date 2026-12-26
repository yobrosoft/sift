package auth

import (
	"encoding/base64"
	"encoding/json"
	"strings"
	"testing"
	"time"
)

const testSigningKey = "0123456789abcdef0123456789abcdef"

func TestIssueAndVerifyAccessToken(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)
	token, err := IssueAccessToken("joel", testSigningKey, now)
	if err != nil {
		t.Fatal(err)
	}
	claims, err := VerifyAccessToken(token, testSigningKey, now)
	if err != nil {
		t.Fatal(err)
	}
	if claims.Subject != "joel" || claims.Issuer != AccessTokenIssuer || claims.Role != AccessTokenRole {
		t.Fatalf("claims = %+v", claims)
	}
	if claims.ID == "" {
		t.Fatal("expected jti")
	}
	if !claims.Expires.Equal(now.Add(AccessTokenTTL)) {
		t.Fatalf("exp = %s, want %s", claims.Expires, now.Add(AccessTokenTTL))
	}
}

func TestVerifyAccessTokenRejectsBadTokens(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)
	valid, err := IssueAccessToken("joel", testSigningKey, now)
	if err != nil {
		t.Fatal(err)
	}

	tampered := valid[:len(valid)-2] + "xx"
	expired, err := IssueAccessToken("joel", testSigningKey, now.Add(-AccessTokenTTL-2*time.Minute))
	if err != nil {
		t.Fatal(err)
	}

	none := craftHSToken(t, map[string]any{"alg": "none", "typ": "JWT"}, map[string]any{
		"iss": AccessTokenIssuer, "sub": "joel", "role": "user", "iat": now.Unix(), "exp": now.Add(AccessTokenTTL).Unix(), "jti": "abc",
	}, "sig")
	wrongAlg := craftHSToken(t, map[string]any{"alg": "HS384", "typ": "JWT"}, map[string]any{
		"iss": AccessTokenIssuer, "sub": "joel", "role": "user", "iat": now.Unix(), "exp": now.Add(AccessTokenTTL).Unix(), "jti": "abc",
	}, "sig")
	wrongIss, err := signHS256(testSigningKey, accessHeader{Alg: "HS256", Typ: "JWT"}, accessPayload{
		Iss: "other", Sub: "joel", Role: "user", Iat: now.Unix(), Exp: now.Add(AccessTokenTTL).Unix(), Jti: "abc",
	})
	if err != nil {
		t.Fatal(err)
	}
	wrongRole, err := signHS256(testSigningKey, accessHeader{Alg: "HS256", Typ: "JWT"}, accessPayload{
		Iss: AccessTokenIssuer, Sub: "joel", Role: "curator", Iat: now.Unix(), Exp: now.Add(AccessTokenTTL).Unix(), Jti: "abc",
	})
	if err != nil {
		t.Fatal(err)
	}

	cases := []string{tampered, expired, none, wrongAlg, wrongIss, wrongRole, "not-a-jwt", ""}
	for _, token := range cases {
		if _, err := VerifyAccessToken(token, testSigningKey, now); err == nil {
			t.Fatalf("expected rejection for %q", token)
		}
	}
}

func TestValidateJWTSigningKey(t *testing.T) {
	t.Parallel()

	if err := ValidateJWTSigningKey(""); err != nil {
		t.Fatal(err)
	}
	if err := ValidateJWTSigningKey("short"); err == nil {
		t.Fatal("expected short key rejection")
	}
	if err := ValidateJWTSigningKey(testSigningKey); err != nil {
		t.Fatal(err)
	}
}

func TestRefreshTokenHashIsHexSHA256(t *testing.T) {
	t.Parallel()

	plain, hash, err := NewRefreshToken()
	if err != nil {
		t.Fatal(err)
	}
	if plain == "" || hash == "" {
		t.Fatal("expected token and hash")
	}
	if hash != HashRefreshToken(plain) {
		t.Fatal("hash mismatch")
	}
	if strings.ToLower(hash) != hash || len(hash) != 64 {
		t.Fatalf("hash = %q", hash)
	}
	if strings.Contains(hash, plain) {
		t.Fatal("hash leaked token")
	}
}

func craftHSToken(t *testing.T, header, payload map[string]any, sig string) string {
	t.Helper()
	hb, err := json.Marshal(header)
	if err != nil {
		t.Fatal(err)
	}
	pb, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	return base64.RawURLEncoding.EncodeToString(hb) + "." + base64.RawURLEncoding.EncodeToString(pb) + "." + base64.RawURLEncoding.EncodeToString([]byte(sig))
}
