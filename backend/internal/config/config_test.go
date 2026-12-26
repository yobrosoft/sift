package config

import (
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
}

func TestLoadRequiresAPIKey(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "")
	if _, err := Load(); err == nil {
		t.Fatal("expected error when SIFT_API_KEY is missing")
	}
}

func TestLoadFirestoreRequiresProject(t *testing.T) {
	t.Setenv("SIFT_API_KEY", "test-key")
	t.Setenv("SIFT_STORE", "firestore")
	t.Setenv("SIFT_GCP_PROJECT", "")
	t.Setenv("GOOGLE_CLOUD_PROJECT", "")
	if _, err := Load(); err == nil {
		t.Fatal("expected error when firestore project is missing")
	}
}
