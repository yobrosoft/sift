package config

import (
	"fmt"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/yobrosoft/sift/backend/internal/auth"
)

const (
	StoreMemory    = "memory"
	StoreFirestore = "firestore"
)

type Config struct {
	Port                 string
	APIKey               string
	CuratorAPIKey        string
	ProbeAPIKey          string
	UserID               string
	Store                string
	GCPProject           string
	FirestoreDatabase    string
	WebhookURL           string
	WebhookSecret        string
	RefreshCooldown      time.Duration
	PostTTL              time.Duration
	FeedDefaultLimit     int
	FeedMaxLimit         int
	JWTSigningKey        string
	AppleAudience        string
	AppleUserMap         map[string]string
	AppleAutoProvision   bool
	AppleAutoClaimUserID string
}

func Load() (Config, error) {
	cfg := Config{
		Port:              getenv("PORT", "8080"),
		APIKey:            strings.TrimSpace(os.Getenv("SIFT_API_KEY")),
		CuratorAPIKey:     strings.TrimSpace(os.Getenv("SIFT_CURATOR_API_KEY")),
		ProbeAPIKey:       strings.TrimSpace(os.Getenv("SIFT_PROBE_API_KEY")),
		UserID:            getenv("SIFT_USER_ID", "joel"),
		GCPProject:        firstNonEmpty(os.Getenv("SIFT_GCP_PROJECT"), os.Getenv("GOOGLE_CLOUD_PROJECT")),
		FirestoreDatabase: getenv("SIFT_FIRESTORE_DATABASE", "(default)"),
		WebhookURL:        strings.TrimSpace(os.Getenv("SIFT_REFRESH_WEBHOOK_URL")),
		WebhookSecret:     strings.TrimSpace(os.Getenv("SIFT_REFRESH_WEBHOOK_SECRET")),
		RefreshCooldown:   5 * time.Minute,
		PostTTL:           168 * time.Hour,
		FeedDefaultLimit:  20,
		FeedMaxLimit:      100,
		JWTSigningKey:     strings.TrimSpace(os.Getenv("SIFT_JWT_SIGNING_KEY")),
		AppleAudience:     getenv("SIFT_APPLE_AUDIENCE", auth.DefaultAppleAudience),
	}

	if err := auth.ValidateJWTSigningKey(cfg.JWTSigningKey); err != nil {
		return Config{}, err
	}
	if cfg.APIKey == "" && cfg.CuratorAPIKey == "" && cfg.ProbeAPIKey == "" && cfg.JWTSigningKey == "" {
		return Config{}, fmt.Errorf("at least one of SIFT_API_KEY, SIFT_CURATOR_API_KEY, SIFT_PROBE_API_KEY, or SIFT_JWT_SIGNING_KEY is required")
	}
	if err := auth.ValidateDistinctKeys(cfg.APIKey, cfg.CuratorAPIKey, cfg.ProbeAPIKey); err != nil {
		return Config{}, err
	}

	userMap, err := auth.ParseAppleUserMap(os.Getenv("SIFT_APPLE_USER_MAP"))
	if err != nil {
		return Config{}, err
	}
	cfg.AppleUserMap = userMap

	autoProvision, err := parseOptionalBool("SIFT_APPLE_AUTO_PROVISION", os.Getenv("SIFT_APPLE_AUTO_PROVISION"))
	if err != nil {
		return Config{}, err
	}
	if autoProvision != nil {
		cfg.AppleAutoProvision = *autoProvision
	} else {
		cfg.AppleAutoProvision = len(cfg.AppleUserMap) == 0
	}
	cfg.AppleAutoClaimUserID = strings.TrimSpace(os.Getenv("SIFT_APPLE_AUTO_CLAIM_USER_ID"))
	if cfg.AppleAutoClaimUserID != "" {
		if err := auth.ValidateUserID(cfg.AppleAutoClaimUserID); err != nil {
			return Config{}, fmt.Errorf("SIFT_APPLE_AUTO_CLAIM_USER_ID is not a valid user id")
		}
		for _, userID := range cfg.AppleUserMap {
			if userID == cfg.AppleAutoClaimUserID {
				return Config{}, fmt.Errorf("SIFT_APPLE_AUTO_CLAIM_USER_ID conflicts with SIFT_APPLE_USER_MAP")
			}
		}
	}
	if cfg.UserID == "" {
		return Config{}, fmt.Errorf("SIFT_USER_ID is required")
	}
	if strings.Contains(cfg.UserID, "/") {
		return Config{}, fmt.Errorf("SIFT_USER_ID must not contain '/'")
	}

	store := strings.ToLower(strings.TrimSpace(os.Getenv("SIFT_STORE")))
	if store == "" {
		if cfg.GCPProject != "" {
			store = StoreFirestore
		} else {
			store = StoreMemory
		}
	}
	if store != StoreMemory && store != StoreFirestore {
		return Config{}, fmt.Errorf("SIFT_STORE must be %q or %q", StoreMemory, StoreFirestore)
	}
	cfg.Store = store
	if cfg.Store == StoreFirestore && cfg.GCPProject == "" {
		return Config{}, fmt.Errorf("SIFT_GCP_PROJECT or GOOGLE_CLOUD_PROJECT is required when SIFT_STORE=firestore")
	}
	if cfg.Store == StoreMemory && strings.TrimSpace(os.Getenv("K_SERVICE")) != "" {
		return Config{}, fmt.Errorf("SIFT_STORE=memory is not allowed on Cloud Run; set SIFT_STORE=firestore and a GCP project")
	}

	if cfg.WebhookURL != "" {
		if err := validateWebhookURL(cfg.WebhookURL); err != nil {
			return Config{}, err
		}
	}

	if raw := strings.TrimSpace(os.Getenv("SIFT_REFRESH_COOLDOWN")); raw != "" {
		d, err := time.ParseDuration(raw)
		if err != nil {
			return Config{}, fmt.Errorf("SIFT_REFRESH_COOLDOWN: %w", err)
		}
		if d <= 0 {
			return Config{}, fmt.Errorf("SIFT_REFRESH_COOLDOWN must be positive")
		}
		cfg.RefreshCooldown = d
	}

	if raw := strings.TrimSpace(os.Getenv("SIFT_POST_TTL")); raw != "" {
		d, err := time.ParseDuration(raw)
		if err != nil {
			return Config{}, fmt.Errorf("SIFT_POST_TTL: %w", err)
		}
		if d <= 0 {
			return Config{}, fmt.Errorf("SIFT_POST_TTL must be positive")
		}
		cfg.PostTTL = d
	}

	if raw := strings.TrimSpace(os.Getenv("SIFT_FEED_DEFAULT_LIMIT")); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n <= 0 {
			return Config{}, fmt.Errorf("SIFT_FEED_DEFAULT_LIMIT must be a positive integer")
		}
		cfg.FeedDefaultLimit = n
	}
	if raw := strings.TrimSpace(os.Getenv("SIFT_FEED_MAX_LIMIT")); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n <= 0 {
			return Config{}, fmt.Errorf("SIFT_FEED_MAX_LIMIT must be a positive integer")
		}
		cfg.FeedMaxLimit = n
	}
	if cfg.FeedDefaultLimit > cfg.FeedMaxLimit {
		return Config{}, fmt.Errorf("SIFT_FEED_DEFAULT_LIMIT cannot exceed SIFT_FEED_MAX_LIMIT")
	}

	return cfg, nil
}

func getenv(key, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return fallback
}

func firstNonEmpty(values ...string) string {
	for _, v := range values {
		if strings.TrimSpace(v) != "" {
			return strings.TrimSpace(v)
		}
	}
	return ""
}

func parseOptionalBool(name, raw string) (*bool, error) {
	switch strings.TrimSpace(raw) {
	case "":
		return nil, nil
	case "true":
		v := true
		return &v, nil
	case "false":
		v := false
		return &v, nil
	default:
		return nil, fmt.Errorf("%s must be true or false", name)
	}
}

func validateWebhookURL(raw string) error {
	u, err := url.Parse(raw)
	if err != nil {
		return fmt.Errorf("SIFT_REFRESH_WEBHOOK_URL: %w", err)
	}
	if (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" {
		return fmt.Errorf("SIFT_REFRESH_WEBHOOK_URL must be an absolute http or https URL")
	}
	return nil
}
