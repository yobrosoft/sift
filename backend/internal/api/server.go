package api

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"sync"
	"time"

	"github.com/yobrosoft/sift/backend/internal/auth"
	"github.com/yobrosoft/sift/backend/internal/store"
	"github.com/yobrosoft/sift/backend/internal/webhook"
)

const maxBodyBytes = 1 << 20

// Clock supplies the current time so tests can control cooldowns.
type Clock interface {
	Now() time.Time
}

type realClock struct{}

func (realClock) Now() time.Time { return time.Now().UTC() }

// Options configures the HTTP API.
type Options struct {
	Store                store.Store
	Auth                 auth.Middleware
	Webhook              webhook.Client
	Logger               *slog.Logger
	Clock                Clock
	RefreshCooldown      time.Duration
	PostTTL              time.Duration
	LeadTTL              time.Duration
	LeadMaxTTL           time.Duration
	FeedDefaultLimit     int
	FeedMaxLimit         int
	ReadyTimeout         time.Duration
	ReadyCacheTTL        time.Duration
	AppleVerifier        *auth.AppleVerifier
	AppleUsers           map[string]string
	AppleAutoProvision   bool
	AppleAutoClaimUserID string
	JWTSigningKey        string
}

// Server is the Sift REST API.
type Server struct {
	store                store.Store
	auth                 auth.Middleware
	webhook              webhook.Client
	logger               *slog.Logger
	clock                Clock
	refreshCooldown      time.Duration
	postTTL              time.Duration
	leadTTL              time.Duration
	leadMaxTTL           time.Duration
	feedDefaultLimit     int
	feedMaxLimit         int
	readyTimeout         time.Duration
	readyCacheTTL        time.Duration
	readyMu              sync.Mutex
	readyOKUntil         time.Time
	handler              http.Handler
	appleVerifier        *auth.AppleVerifier
	appleUsers           map[string]string
	appleAutoProvision   bool
	appleAutoClaimUserID string
	jwtSigningKey        string
}

func NewServer(opts Options) *Server {
	if opts.Logger == nil {
		opts.Logger = slog.Default()
	}
	if opts.Clock == nil {
		opts.Clock = realClock{}
	}
	if opts.RefreshCooldown <= 0 {
		opts.RefreshCooldown = 5 * time.Minute
	}
	if opts.PostTTL <= 0 {
		opts.PostTTL = 168 * time.Hour
	}
	if opts.LeadTTL <= 0 {
		opts.LeadTTL = 7 * 24 * time.Hour
	}
	if opts.LeadMaxTTL <= 0 {
		opts.LeadMaxTTL = 14 * 24 * time.Hour
	}
	if opts.LeadMaxTTL < opts.LeadTTL {
		opts.LeadMaxTTL = opts.LeadTTL
	}
	if opts.FeedDefaultLimit <= 0 {
		opts.FeedDefaultLimit = 20
	}
	if opts.FeedMaxLimit <= 0 {
		opts.FeedMaxLimit = 100
	}
	if opts.ReadyTimeout <= 0 {
		opts.ReadyTimeout = 2 * time.Second
	}
	if opts.ReadyCacheTTL <= 0 {
		opts.ReadyCacheTTL = 5 * time.Second
	}

	if opts.Auth.Now == nil {
		opts.Auth.Now = opts.Clock.Now
	}
	if opts.JWTSigningKey != "" && opts.Auth.JWTSigningKey == "" {
		opts.Auth.JWTSigningKey = opts.JWTSigningKey
	}

	s := &Server{
		store:                opts.Store,
		auth:                 opts.Auth,
		webhook:              opts.Webhook,
		logger:               opts.Logger,
		clock:                opts.Clock,
		refreshCooldown:      opts.RefreshCooldown,
		postTTL:              opts.PostTTL,
		leadTTL:              opts.LeadTTL,
		leadMaxTTL:           opts.LeadMaxTTL,
		feedDefaultLimit:     opts.FeedDefaultLimit,
		feedMaxLimit:         opts.FeedMaxLimit,
		readyTimeout:         opts.ReadyTimeout,
		readyCacheTTL:        opts.ReadyCacheTTL,
		appleVerifier:        opts.AppleVerifier,
		appleUsers:           opts.AppleUsers,
		appleAutoProvision:   opts.AppleAutoProvision,
		appleAutoClaimUserID: opts.AppleAutoClaimUserID,
		jwtSigningKey:        opts.JWTSigningKey,
	}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /health", s.handleHealth)
	mux.HandleFunc("GET /ready", s.handleReady)
	mux.HandleFunc("POST /v1/auth/apple", s.handleAppleAuth)
	mux.HandleFunc("POST /v1/auth/refresh", s.handleAuthRefresh)
	mux.HandleFunc("POST /v1/auth/logout", s.handleAuthLogout)

	v1 := http.NewServeMux()
	v1.Handle("GET /v1/feed", auth.RequireRoles(auth.RoleUser, auth.RoleProbe)(http.HandlerFunc(s.handleFeed)))
	v1.Handle("POST /v1/posts", auth.RequireRoles(auth.RoleUser, auth.RoleCurator)(http.HandlerFunc(s.handleUpsertPosts)))
	v1.Handle("GET /v1/instructions", auth.RequireRoles(auth.RoleUser, auth.RoleCurator)(http.HandlerFunc(s.handleGetInstructions)))
	v1.Handle("PUT /v1/instructions", auth.RequireRoles(auth.RoleUser)(http.HandlerFunc(s.handlePutInstructions)))
	v1.Handle("GET /v1/leads", auth.RequireRoles(auth.RoleUser, auth.RoleCurator)(http.HandlerFunc(s.handleGetLeads)))
	v1.Handle("PUT /v1/leads", auth.RequireRoles(auth.RoleUser)(http.HandlerFunc(s.handlePutLeads)))
	v1.Handle("POST /v1/refresh", auth.RequireRoles(auth.RoleUser)(http.HandlerFunc(s.handleRefresh)))
	mux.Handle("/v1/", s.auth.Wrap(auth.RestrictRoles(v1)))

	s.handler = s.logRequests(mux)
	return s
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s.handler.ServeHTTP(w, r)
}

func (s *Server) handleHealth(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

func (s *Server) handleReady(w http.ResponseWriter, r *http.Request) {
	if s.readyCacheHit() {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ready"})
		return
	}

	ctx, cancel := context.WithTimeout(r.Context(), s.readyTimeout)
	defer cancel()

	if s.store == nil {
		s.logger.Error("readiness check failed", "reason", "store is not configured")
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"status": "not_ready"})
		return
	}
	if err := s.store.Ping(ctx); err != nil {
		s.logger.Error("readiness check failed")
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"status": "not_ready"})
		return
	}
	s.markReady()
	writeJSON(w, http.StatusOK, map[string]string{"status": "ready"})
}

func (s *Server) readyCacheHit() bool {
	s.readyMu.Lock()
	defer s.readyMu.Unlock()
	return !s.readyOKUntil.IsZero() && s.clock.Now().Before(s.readyOKUntil)
}

func (s *Server) markReady() {
	s.readyMu.Lock()
	defer s.readyMu.Unlock()
	s.readyOKUntil = s.clock.Now().Add(s.readyCacheTTL)
}

func (s *Server) userID(r *http.Request) (string, bool) {
	return auth.UserIDFromContext(r.Context())
}

func (s *Server) logRequests(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		rw := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(rw, r)
		s.logger.Info("request",
			"method", r.Method,
			"path", r.URL.Path,
			"status", rw.status,
			"duration_ms", time.Since(start).Milliseconds(),
		)
	})
}

type statusRecorder struct {
	http.ResponseWriter
	status int
}

func (r *statusRecorder) WriteHeader(status int) {
	r.status = status
	r.ResponseWriter.WriteHeader(status)
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}

func writeError(w http.ResponseWriter, status int, message string) {
	writeJSON(w, status, map[string]string{"error": message})
}

func decodeJSON(w http.ResponseWriter, r *http.Request, dst any) bool {
	return decodeJSONWith(w, r, dst, false)
}

func decodeJSONStrict(w http.ResponseWriter, r *http.Request, dst any) bool {
	return decodeJSONWith(w, r, dst, true)
}

func decodeJSONWith(w http.ResponseWriter, r *http.Request, dst any, strict bool) bool {
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	dec := json.NewDecoder(r.Body)
	if strict {
		dec.DisallowUnknownFields()
	}
	if err := dec.Decode(dst); err != nil {
		var maxBytes *http.MaxBytesError
		if errors.As(err, &maxBytes) {
			writeError(w, http.StatusRequestEntityTooLarge, "request body too large")
			return false
		}
		writeError(w, http.StatusBadRequest, "invalid JSON body")
		return false
	}
	if err := dec.Decode(&struct{}{}); err != io.EOF {
		writeError(w, http.StatusBadRequest, "invalid JSON body")
		return false
	}
	return true
}

func parseLimit(raw string, def, max int) (int, error) {
	if raw == "" {
		return def, nil
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n <= 0 {
		return 0, errInvalidLimit
	}
	if n > max {
		return max, nil
	}
	return n, nil
}

var errInvalidLimit = &limitError{}

type limitError struct{}

func (e *limitError) Error() string { return "limit must be a positive integer" }
