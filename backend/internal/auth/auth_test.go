package auth

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestMiddlewareInjectsUserID(t *testing.T) {
	t.Parallel()

	mw := Middleware{APIKey: "secret-key", UserID: "joel"}
	handler := mw.Wrap(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		userID, ok := UserIDFromContext(r.Context())
		if !ok || userID != "joel" {
			t.Fatalf("user_id = %q, ok=%v", userID, ok)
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
	}
}
