package auth

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestMiddlewareInjectsUserIDAndRole(t *testing.T) {
	t.Parallel()

	mw := Middleware{APIKey: "secret-key", UserID: "joel"}
	handler := mw.Wrap(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		userID, ok := UserIDFromContext(r.Context())
		if !ok || userID != "joel" {
			t.Fatalf("user_id = %q, ok=%v", userID, ok)
		}
		role, ok := RoleFromContext(r.Context())
		if !ok || role != RoleUser {
			t.Fatalf("role = %q, ok=%v", role, ok)
		}
		w.WriteHeader(http.StatusNoContent)
	}))

	req := httptest.NewRequest(http.MethodGet, "/v1/feed", nil)
	req.Header.Set("Authorization", "Bearer secret-key")
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("status = %d, want 204", rec.Code)
	}
}

func TestMiddlewareMapsRoleScopedKeys(t *testing.T) {
	t.Parallel()

	mw := Middleware{
		APIKey:        "user-key",
		CuratorAPIKey: "curator-key",
		ProbeAPIKey:   "probe-key",
		UserID:        "joel",
	}

	cases := []struct {
		key  string
		want Role
	}{
		{"user-key", RoleUser},
		{"curator-key", RoleCurator},
		{"probe-key", RoleProbe},
	}
	for _, tc := range cases {
		handler := mw.Wrap(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			role, ok := RoleFromContext(r.Context())
			if !ok || role != tc.want {
				t.Fatalf("key role = %q, ok=%v, want %q", role, ok, tc.want)
			}
			w.WriteHeader(http.StatusNoContent)
		}))
		req := httptest.NewRequest(http.MethodGet, "/v1/feed", nil)
		req.Header.Set("Authorization", "Bearer "+tc.key)
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusNoContent {
			t.Fatalf("key mapped to %s: status = %d, want 204", tc.want, rec.Code)
		}
	}
}

func TestMiddlewareAcceptsAccessJWTScopedToSubject(t *testing.T) {
	t.Parallel()

	now := time.Date(2026, 12, 26, 2, 20, 0, 0, time.UTC)
	token, err := IssueAccessToken("nicole", testSigningKey, now)
	if err != nil {
		t.Fatal(err)
	}

	mw := Middleware{
		APIKey:        "secret-key",
		UserID:        "joel",
		JWTSigningKey: testSigningKey,
		Now:           func() time.Time { return now },
	}
	handler := mw.Wrap(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		userID, ok := UserIDFromContext(r.Context())
		if !ok || userID != "nicole" {
			t.Fatalf("user_id = %q, ok=%v", userID, ok)
		}
		role, ok := RoleFromContext(r.Context())
		if !ok || role != RoleUser {
			t.Fatalf("role = %q, ok=%v", role, ok)
		}
		w.WriteHeader(http.StatusNoContent)
	}))

	req := httptest.NewRequest(http.MethodGet, "/v1/feed", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("status = %d, want 204", rec.Code)
	}
}

func TestMiddlewareRejectsBadCredentials(t *testing.T) {
	t.Parallel()

	mw := Middleware{APIKey: "secret-key", UserID: "joel"}
	handler := mw.Wrap(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Fatal("handler should not run")
	}))

	cases := []string{"", "Bearer wrong", "Basic secret-key", "Bearer "}
	for _, header := range cases {
		req := httptest.NewRequest(http.MethodGet, "/v1/feed", nil)
		if header != "" {
			req.Header.Set("Authorization", header)
		}
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("header %q: status = %d, want 401", header, rec.Code)
		}
		if rec.Header().Get("WWW-Authenticate") == "" {
			t.Fatalf("header %q: missing WWW-Authenticate", header)
		}
		var body map[string]string
		if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
			t.Fatalf("header %q: body is not JSON: %v", header, err)
		}
		if body["error"] != "unauthorized" {
			t.Fatalf("header %q: error = %q, want unauthorized", header, body["error"])
		}
	}
}

func TestRequireRolesForbidsDisallowedRole(t *testing.T) {
	t.Parallel()

	handler := RequireRoles(RoleUser)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Fatal("handler should not run")
	}))

	req := httptest.NewRequest(http.MethodGet, "/v1/feed", nil)
	req = req.WithContext(WithRole(req.Context(), RoleProbe))
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("status = %d, want 403", rec.Code)
	}
	var body map[string]string
	if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
		t.Fatal(err)
	}
	if body["error"] != "forbidden" {
		t.Fatalf("error = %q, want forbidden", body["error"])
	}
}

func TestRoleAllowsLeastPrivilegeMatrix(t *testing.T) {
	t.Parallel()

	type route struct {
		method string
		path   string
	}
	routes := []route{
		{http.MethodGet, "/v1/feed"},
		{http.MethodPost, "/v1/posts"},
		{http.MethodGet, "/v1/instructions"},
		{http.MethodPut, "/v1/instructions"},
		{http.MethodGet, "/v1/leads"},
		{http.MethodPut, "/v1/leads"},
		{http.MethodPost, "/v1/refresh"},
		{http.MethodGet, "/v1/unknown"},
	}
	allowed := map[Role]map[route]bool{
		RoleUser: {
			{http.MethodGet, "/v1/feed"}:         true,
			{http.MethodPost, "/v1/posts"}:       true,
			{http.MethodGet, "/v1/instructions"}: true,
			{http.MethodPut, "/v1/instructions"}: true,
			{http.MethodGet, "/v1/leads"}:        true,
			{http.MethodPut, "/v1/leads"}:        true,
			{http.MethodPost, "/v1/refresh"}:     true,
			{http.MethodGet, "/v1/unknown"}:      true,
		},
		RoleCurator: {
			{http.MethodPost, "/v1/posts"}:       true,
			{http.MethodGet, "/v1/instructions"}: true,
			{http.MethodGet, "/v1/leads"}:        true,
		},
		RoleProbe: {
			{http.MethodGet, "/v1/feed"}: true,
		},
	}
	for role, want := range allowed {
		for _, rt := range routes {
			got := RoleAllows(role, rt.method, rt.path)
			if got != want[rt] {
				t.Fatalf("RoleAllows(%s, %s %s) = %v, want %v", role, rt.method, rt.path, got, want[rt])
			}
		}
	}
}

func TestValidateDistinctKeys(t *testing.T) {
	t.Parallel()

	if err := ValidateDistinctKeys("", "", ""); err != nil {
		t.Fatalf("empty keys: %v", err)
	}
	if err := ValidateDistinctKeys("same", "same", ""); err == nil {
		t.Fatal("expected error when user and curator keys collide")
	}
	if err := ValidateDistinctKeys("same", "", "same"); err == nil {
		t.Fatal("expected error when user and probe keys collide")
	}
	if err := ValidateDistinctKeys("", "same", "same"); err == nil {
		t.Fatal("expected error when curator and probe keys collide")
	}
	if err := ValidateDistinctKeys("user", "", ""); err != nil {
		t.Fatalf("user-only keys: %v", err)
	}
	if err := ValidateDistinctKeys("", "curator", ""); err != nil {
		t.Fatalf("curator-only keys: %v", err)
	}
	if err := ValidateDistinctKeys("", "", "probe"); err != nil {
		t.Fatalf("probe-only keys: %v", err)
	}
	if err := ValidateDistinctKeys("user", "curator", "probe"); err != nil {
		t.Fatalf("distinct keys: %v", err)
	}
	if err := ValidateDistinctKeys(" same ", "same", ""); err == nil {
		t.Fatal("expected error when trimmed keys collide")
	}

	secret := "super-secret-collision-value"
	err := ValidateDistinctKeys(secret, secret, "")
	if err == nil {
		t.Fatal("expected collision error")
	}
	if strings.Contains(err.Error(), secret) {
		t.Fatal("validation error leaked a key value")
	}
}
