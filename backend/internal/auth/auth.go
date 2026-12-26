package auth

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"
)

// Role is the caller identity attached to an authenticated request.
type Role string

const (
	RoleUser    Role = "user"
	RoleCurator Role = "curator"
	RoleProbe   Role = "probe"
)

type ctxKey int

const (
	userIDKey ctxKey = 1
	roleKey   ctxKey = 2
)

// Middleware authenticates requests and injects user_id and role into the context.
type Middleware struct {
	APIKey        string
	CuratorAPIKey string
	ProbeAPIKey   string
	UserID        string
	JWTSigningKey string
	Now           func() time.Time
}

func (m Middleware) Wrap(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		role, userID, ok := m.authenticate(r.Header.Get("Authorization"))
		if !ok {
			WriteUnauthorized(w)
			return
		}
		ctx := WithUserID(r.Context(), userID)
		ctx = WithRole(ctx, role)
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

// RequireRoles rejects authenticated callers whose role is not in roles.
func RequireRoles(roles ...Role) func(http.Handler) http.Handler {
	allowed := make(map[Role]struct{}, len(roles))
	for _, role := range roles {
		allowed[role] = struct{}{}
	}
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			role, ok := RoleFromContext(r.Context())
			if !ok {
				WriteUnauthorized(w)
				return
			}
			if _, ok := allowed[role]; !ok {
				WriteForbidden(w)
				return
			}
			next.ServeHTTP(w, r)
		})
	}
}

// RoleAllows reports whether role may call method+path under /v1/*.
// RoleUser may call every /v1/* route so unknown methods and paths stay idiomatic.
func RoleAllows(role Role, method, path string) bool {
	switch role {
	case RoleUser:
		return true
	case RoleCurator:
		return (method == http.MethodPost && path == "/v1/posts") ||
			(method == http.MethodGet && path == "/v1/instructions")
	case RoleProbe:
		return method == http.MethodGet && path == "/v1/feed"
	default:
		return false
	}
}

// RestrictRoles enforces RoleAllows after authentication.
func RestrictRoles(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		role, ok := RoleFromContext(r.Context())
		if !ok {
			WriteUnauthorized(w)
			return
		}
		if !RoleAllows(role, r.Method, r.URL.Path) {
			WriteForbidden(w)
			return
		}
		next.ServeHTTP(w, r)
	})
}

// ValidateKeys requires at least one machine credential and rejects duplicate non-empty keys.
// Error messages name the env vars and never include key values.
func ValidateKeys(userKey, curatorKey, probeKey string) error {
	userKey = strings.TrimSpace(userKey)
	curatorKey = strings.TrimSpace(curatorKey)
	probeKey = strings.TrimSpace(probeKey)
	if userKey == "" && curatorKey == "" && probeKey == "" {
		return errors.New("at least one of SIFT_API_KEY, SIFT_CURATOR_API_KEY, or SIFT_PROBE_API_KEY is required")
	}
	return ValidateDistinctKeys(userKey, curatorKey, probeKey)
}

// ValidateDistinctKeys rejects duplicate non-empty machine keys. Empty keys are allowed.
func ValidateDistinctKeys(userKey, curatorKey, probeKey string) error {
	userKey = strings.TrimSpace(userKey)
	curatorKey = strings.TrimSpace(curatorKey)
	probeKey = strings.TrimSpace(probeKey)
	if userKey != "" && curatorKey != "" && userKey == curatorKey {
		return errors.New("SIFT_API_KEY and SIFT_CURATOR_API_KEY must be distinct")
	}
	if userKey != "" && probeKey != "" && userKey == probeKey {
		return errors.New("SIFT_API_KEY and SIFT_PROBE_API_KEY must be distinct")
	}
	if curatorKey != "" && probeKey != "" && curatorKey == probeKey {
		return errors.New("SIFT_CURATOR_API_KEY and SIFT_PROBE_API_KEY must be distinct")
	}
	return nil
}

func (m Middleware) authenticate(header string) (Role, string, bool) {
	token, ok := bearerToken(header)
	if !ok {
		return "", "", false
	}

	userMatch := matchKey(token, m.APIKey)
	curatorMatch := matchKey(token, m.CuratorAPIKey)
	probeMatch := matchKey(token, m.ProbeAPIKey)

	switch {
	case userMatch:
		return RoleUser, m.UserID, true
	case curatorMatch:
		return RoleCurator, m.UserID, true
	case probeMatch:
		return RoleProbe, m.UserID, true
	}

	if m.JWTSigningKey == "" {
		return "", "", false
	}
	claims, err := VerifyAccessToken(token, m.JWTSigningKey, m.now())
	if err != nil {
		return "", "", false
	}
	return RoleUser, claims.Subject, true
}

func (m Middleware) now() time.Time {
	if m.Now != nil {
		return m.Now()
	}
	return time.Now().UTC()
}

func bearerToken(header string) (string, bool) {
	const prefix = "Bearer "
	if len(header) < len(prefix) || !strings.EqualFold(header[:len(prefix)], prefix) {
		return "", false
	}
	got := strings.TrimSpace(header[len(prefix):])
	if got == "" {
		return "", false
	}
	return got, true
}

func matchKey(token, apiKey string) bool {
	if apiKey == "" {
		return false
	}
	return secureEqual(token, apiKey)
}

func secureEqual(a, b string) bool {
	sumA := sha256.Sum256([]byte(a))
	sumB := sha256.Sum256([]byte(b))
	return subtle.ConstantTimeCompare(sumA[:], sumB[:]) == 1
}

func WithUserID(ctx context.Context, userID string) context.Context {
	return context.WithValue(ctx, userIDKey, userID)
}

func UserIDFromContext(ctx context.Context) (string, bool) {
	userID, ok := ctx.Value(userIDKey).(string)
	return userID, ok && userID != ""
}

func WithRole(ctx context.Context, role Role) context.Context {
	return context.WithValue(ctx, roleKey, role)
}

func RoleFromContext(ctx context.Context) (Role, bool) {
	role, ok := ctx.Value(roleKey).(Role)
	return role, ok && role != ""
}

func WriteUnauthorized(w http.ResponseWriter) {
	w.Header().Set("WWW-Authenticate", `Bearer realm="sift"`)
	writeAuthError(w, http.StatusUnauthorized, "unauthorized")
}

func WriteForbidden(w http.ResponseWriter) {
	writeAuthError(w, http.StatusForbidden, "forbidden")
}

func writeAuthError(w http.ResponseWriter, status int, message string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": message})
}
