package config

import (
	"strings"
	"testing"
	"time"
)

func TestLoadDefaultsToMemoryWithoutProject(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "test-key")
	t.Setenv("SIFT_STORE", "")
	t.Setenv("SIFT_GCP_PROJECT", "")
	t.Setenv("GOOGLE_CLOUD_PROJECT", "")
	t.Setenv("SIFT_USER_ID", "")
	t.Setenv("PORT", "")
	t.Setenv("SIFT_REFRESH_COOLDOWN", "")
	t.Setenv("SIFT_POST_TTL", "")
	t.Setenv("K_SERVICE", "")
	t.Setenv("SIFT_REFRESH_WEBHOOK_URL", "")

	cfg, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.Store != StoreMemory {
		t.Fatalf("store = %q, want memory", cfg.Store)
	}
	if cfg.UserID != "joel" {
		t.Fatalf("user_id = %q, want joel", cfg.UserID)
	}
	if cfg.Port != "8080" {
		t.Fatalf("port = %q, want 8080", cfg.Port)
	}
	if cfg.RefreshCooldown != 5*time.Minute {
		t.Fatalf("cooldown = %s, want 5m", cfg.RefreshCooldown)
	}
	if cfg.PostTTL != 168*time.Hour {
		t.Fatalf("post ttl = %s, want 168h", cfg.PostTTL)
	}
}

func TestLoadPostTTL(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "test-key")
	t.Setenv("SIFT_STORE", "memory")
	t.Setenv("K_SERVICE", "")
	t.Setenv("SIFT_POST_TTL", "")

	cfg, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.PostTTL != 168*time.Hour {
		t.Fatalf("default post ttl = %s, want 168h", cfg.PostTTL)
	}

	t.Setenv("SIFT_POST_TTL", "24h")
	cfg, err = Load()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.PostTTL != 24*time.Hour {
		t.Fatalf("custom post ttl = %s, want 24h", cfg.PostTTL)
	}

	t.Setenv("SIFT_POST_TTL", "not-a-duration")
	if _, err := Load(); err == nil {
		t.Fatal("expected invalid SIFT_POST_TTL to fail")
	}

	for _, raw := range []string{"0", "0s", "-1h"} {
		t.Setenv("SIFT_POST_TTL", raw)
		if _, err := Load(); err == nil {
			t.Fatalf("expected SIFT_POST_TTL=%q to fail", raw)
		}
	}
}

func TestLoadRequiresAPIKey(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "")
	t.Setenv("SIFT_CURATOR_API_KEY", "")
	t.Setenv("SIFT_PROBE_API_KEY", "")
	t.Setenv("SIFT_JWT_SIGNING_KEY", "")
	if _, err := Load(); err == nil {
		t.Fatal("expected error when no API keys are configured")
	}
}

func TestLoadAllowsJWTOnlyStartup(t *testing.T) {
	t.Setenv("SIFT_STORE", "memory")
	t.Setenv("K_SERVICE", "")
	t.Setenv("SIFT_API_KEY", "")
	t.Setenv("SIFT_CURATOR_API_KEY", "")
	t.Setenv("SIFT_PROBE_API_KEY", "")
	t.Setenv("SIFT_JWT_SIGNING_KEY", "0123456789abcdef0123456789abcdef")
	t.Setenv("SIFT_APPLE_USER_MAP", "001234.abcd=joel")
	cfg, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.JWTSigningKey == "" || cfg.APIKey != "" {
		t.Fatal("expected JWT-only config to load")
	}
	if cfg.AppleUserMap["001234.abcd"] != "joel" {
		t.Fatalf("apple user map = %#v", cfg.AppleUserMap)
	}
}

func TestLoadRejectsShortJWTSigningKey(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "test-key")
	t.Setenv("SIFT_STORE", "memory")
	t.Setenv("K_SERVICE", "")
	secret := "too-short-jwt-key"
	t.Setenv("SIFT_JWT_SIGNING_KEY", secret)
	_, err := Load()
	if err == nil {
		t.Fatal("expected short signing key rejection")
	}
	if strings.Contains(err.Error(), secret) {
		t.Fatal("signing key error leaked the key")
	}
}

func TestLoadAllowsJWTOnlyStartupWithoutAppleUserMap(t *testing.T) {
	t.Setenv("SIFT_STORE", "memory")
	t.Setenv("K_SERVICE", "")
	t.Setenv("SIFT_API_KEY", "")
	t.Setenv("SIFT_CURATOR_API_KEY", "")
	t.Setenv("SIFT_PROBE_API_KEY", "")
	t.Setenv("SIFT_JWT_SIGNING_KEY", "0123456789abcdef0123456789abcdef")
	t.Setenv("SIFT_APPLE_USER_MAP", "")
	t.Setenv("SIFT_APPLE_AUTO_PROVISION", "")
	t.Setenv("SIFT_APPLE_AUTO_CLAIM_USER_ID", "  joel  ")
	cfg, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if len(cfg.AppleUserMap) != 0 {
		t.Fatalf("apple user map = %#v, want empty", cfg.AppleUserMap)
	}
	if !cfg.AppleAutoProvision {
		t.Fatal("empty apple user map should default auto-provisioning on")
	}
	if cfg.AppleAutoClaimUserID != "joel" {
		t.Fatalf("claim user id = %q, want joel", cfg.AppleAutoClaimUserID)
	}
}

func TestLoadParsesAppleAutoProvisionExplicitly(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "test-key")
	t.Setenv("SIFT_STORE", "memory")
	t.Setenv("K_SERVICE", "")
	t.Setenv("SIFT_JWT_SIGNING_KEY", "")
	t.Setenv("SIFT_APPLE_USER_MAP", "")
	t.Setenv("SIFT_APPLE_AUTO_PROVISION", " true ")
	cfg, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if !cfg.AppleAutoProvision {
		t.Fatal("expected SIFT_APPLE_AUTO_PROVISION=true to enable auto-provisioning")
	}

	t.Setenv("SIFT_APPLE_AUTO_PROVISION", "false")
	cfg, err = Load()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.AppleAutoProvision {
		t.Fatal("expected SIFT_APPLE_AUTO_PROVISION=false to disable auto-provisioning")
	}

	t.Setenv("SIFT_APPLE_USER_MAP", "001234.abcd=joel")
	t.Setenv("SIFT_APPLE_AUTO_PROVISION", "")
	cfg, err = Load()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.AppleAutoProvision {
		t.Fatal("non-empty apple user map should default auto-provisioning off")
	}

	t.Setenv("SIFT_APPLE_AUTO_PROVISION", "TRUE")
	if _, err := Load(); err == nil {
		t.Fatal("expected rejection of non-canonical auto-provision value")
	}
}

func TestLoadHonorsExplicitAppleAutoProvisionFalseWithEmptyUserMap(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "test-key")
	t.Setenv("SIFT_STORE", "memory")
	t.Setenv("K_SERVICE", "")
	t.Setenv("SIFT_JWT_SIGNING_KEY", "")
	t.Setenv("SIFT_APPLE_USER_MAP", "")
	t.Setenv("SIFT_APPLE_AUTO_PROVISION", "false")
	cfg, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.AppleAutoProvision {
		t.Fatal("explicit SIFT_APPLE_AUTO_PROVISION=false should disable auto-provisioning even with an empty user map")
	}
}

func TestLoadRejectsAppleAutoClaimUserIDCollision(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "test-key")
	t.Setenv("SIFT_STORE", "memory")
	t.Setenv("K_SERVICE", "")
	t.Setenv("SIFT_JWT_SIGNING_KEY", "")
	t.Setenv("SIFT_APPLE_USER_MAP", "001234.abcd=joel,005678.efgh=nicole")
	t.Setenv("SIFT_APPLE_AUTO_PROVISION", "true")
	t.Setenv("SIFT_APPLE_AUTO_CLAIM_USER_ID", "joel")
	_, err := Load()
	if err == nil {
		t.Fatal("expected claim user id collision with apple user map to fail startup")
	}
	if strings.Contains(err.Error(), "001234.abcd") {
		t.Fatal("collision error leaked a mapping value")
	}
}

func TestLoadRejectsInvalidAppleAutoClaimUserID(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "test-key")
	t.Setenv("SIFT_STORE", "memory")
	t.Setenv("K_SERVICE", "")
	t.Setenv("SIFT_JWT_SIGNING_KEY", "")
	t.Setenv("SIFT_APPLE_AUTO_CLAIM_USER_ID", "joel/admin")
	if _, err := Load(); err == nil {
		t.Fatal("expected invalid claim user id rejection")
	}
	t.Setenv("SIFT_APPLE_AUTO_CLAIM_USER_ID", "joel..admin")
	if _, err := Load(); err == nil {
		t.Fatal("expected claim user id containing '..' to be rejected")
	}
}

func TestLoadRejectsMalformedAppleUserMap(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "test-key")
	t.Setenv("SIFT_STORE", "memory")
	t.Setenv("K_SERVICE", "")
	t.Setenv("SIFT_JWT_SIGNING_KEY", "")
	secret := "001234.secret-sub=joel,broken"
	t.Setenv("SIFT_APPLE_USER_MAP", secret)
	_, err := Load()
	if err == nil {
		t.Fatal("expected malformed apple user map rejection")
	}
	if strings.Contains(err.Error(), "001234.secret-sub") {
		t.Fatal("user map error leaked a mapping value")
	}
}

func TestLoadAcceptsRoleScopedKeysWithoutUserKey(t *testing.T) {
	t.Setenv("SIFT_STORE", "memory")
	t.Setenv("K_SERVICE", "")
	t.Setenv("SIFT_API_KEY", "")
	t.Setenv("SIFT_PROBE_API_KEY", "")
	t.Setenv("SIFT_CURATOR_API_KEY", "curator-only")
	cfg, err := Load()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.CuratorAPIKey != "curator-only" || cfg.APIKey != "" {
		t.Fatal("expected curator-only config to load without SIFT_API_KEY")
	}

	t.Setenv("SIFT_CURATOR_API_KEY", "")
	t.Setenv("SIFT_PROBE_API_KEY", "probe-only")
	cfg, err = Load()
	if err != nil {
		t.Fatal(err)
	}
	if cfg.ProbeAPIKey != "probe-only" || cfg.APIKey != "" {
		t.Fatal("expected probe-only config to load without SIFT_API_KEY")
	}
}

func TestLoadRejectsDuplicateRoleKeys(t *testing.T) {
	t.Setenv("SIFT_STORE", "memory")
	t.Setenv("K_SERVICE", "")
	secret := "duplicate-role-key"
	pairs := [][3]string{
		{secret, secret, ""},
		{secret, "", secret},
		{"", secret, secret},
	}
	for _, keys := range pairs {
		t.Setenv("SIFT_API_KEY", keys[0])
		t.Setenv("SIFT_CURATOR_API_KEY", keys[1])
		t.Setenv("SIFT_PROBE_API_KEY", keys[2])
		_, err := Load()
		if err == nil {
			t.Fatal("expected duplicate key error")
		}
		if strings.Contains(err.Error(), secret) {
			t.Fatal("duplicate key error leaked a key value")
		}
	}
}

func TestLoadFirestoreRequiresProject(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "test-key")
	t.Setenv("SIFT_STORE", "firestore")
	t.Setenv("SIFT_GCP_PROJECT", "")
	t.Setenv("GOOGLE_CLOUD_PROJECT", "")
	t.Setenv("K_SERVICE", "")
	if _, err := Load(); err == nil {
		t.Fatal("expected error when firestore project is missing")
	}
}

func TestLoadRejectsMemoryStoreOnCloudRun(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "test-key")
	t.Setenv("SIFT_STORE", "")
	t.Setenv("SIFT_GCP_PROJECT", "")
	t.Setenv("GOOGLE_CLOUD_PROJECT", "")
	t.Setenv("K_SERVICE", "sift-api")
	if _, err := Load(); err == nil {
		t.Fatal("expected Cloud Run to reject the in-memory store")
	}
}

func TestLoadRejectsUserIDWithSlash(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "test-key")
	t.Setenv("SIFT_USER_ID", "joel/admin")
	t.Setenv("K_SERVICE", "")
	if _, err := Load(); err == nil {
		t.Fatal("expected error when SIFT_USER_ID contains '/'")
	}
}

func TestLoadRejectsInvalidWebhookURL(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "test-key")
	t.Setenv("SIFT_STORE", "memory")
	t.Setenv("K_SERVICE", "")
	t.Setenv("SIFT_REFRESH_WEBHOOK_URL", "not-a-url")
	if _, err := Load(); err == nil {
		t.Fatal("expected error for invalid webhook URL")
	}
}
