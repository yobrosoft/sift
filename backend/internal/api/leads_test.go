package api

import (
	"bytes"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/yobrosoft/sift/backend/internal/auth"
	"github.com/yobrosoft/sift/backend/internal/model"
	"github.com/yobrosoft/sift/backend/internal/store"
)

func TestLeadsPutGetRoundTrip(t *testing.T) {
	env := newTestEnv(t, true)

	empty := env.do(t, http.MethodGet, "/v1/leads", nil, true)
	if empty.StatusCode != http.StatusOK {
		t.Fatalf("empty get status = %d, want 200", empty.StatusCode)
	}
	var initial model.Leads
	decodeBody(t, empty, &initial)
	if len(initial.Leads) != 0 || initial.UpdatedAt != nil {
		t.Fatalf("empty leads = %+v", initial)
	}

	put := env.do(t, http.MethodPut, "/v1/leads", map[string]any{
		"leads": []map[string]any{
			{"kind": "topicQuery", "value": "  lean   4  crdt ", "weight": 0.4},
			{"kind": "xHandle", "value": "@Ada", "weight": 0.9},
		},
	}, true)
	if put.StatusCode != http.StatusOK {
		t.Fatalf("put status = %d, want 200", put.StatusCode)
	}
	var saved model.Leads
	decodeBody(t, put, &saved)
	if len(saved.Leads) != 2 {
		t.Fatalf("saved leads = %+v", saved.Leads)
	}
	if saved.Leads[0].Kind != model.LeadKindXHandle || saved.Leads[0].Value != "@ada" {
		t.Fatalf("top lead = %+v, want normalized @ada", saved.Leads[0])
	}
	if saved.Leads[1].Value != "lean 4 crdt" {
		t.Fatalf("topic = %q", saved.Leads[1].Value)
	}
	wantExpiry := env.clock.Now().Add(7 * 24 * time.Hour)
	if !saved.Leads[0].ExpiresAt.Equal(wantExpiry) {
		t.Fatalf("default expires_at = %s, want %s", saved.Leads[0].ExpiresAt, wantExpiry)
	}

	got := env.do(t, http.MethodGet, "/v1/leads", nil, true)
	var listed model.Leads
	decodeBody(t, got, &listed)
	if len(listed.Leads) != 2 || listed.Leads[0].ID != saved.Leads[0].ID {
		t.Fatalf("get leads = %+v", listed.Leads)
	}

	cleared := env.do(t, http.MethodPut, "/v1/leads", map[string]any{"leads": []any{}}, true)
	if cleared.StatusCode != http.StatusOK {
		t.Fatalf("clear status = %d, want 200", cleared.StatusCode)
	}
	after := env.do(t, http.MethodGet, "/v1/leads", nil, true)
	decodeBody(t, after, &listed)
	if len(listed.Leads) != 0 {
		t.Fatalf("cleared leads = %+v", listed.Leads)
	}
}

func TestLeadsMultiUserIsolation(t *testing.T) {
	env := newAppleAuthEnv(t, true)
	joel := signIn(t, env, "001234.abcd")
	nicole := signIn(t, env, "005678.efgh")

	put := env.put(t, "/v1/leads", joel.AccessToken, map[string]any{
		"leads": []map[string]any{{"kind": "xHandle", "value": "@ada", "weight": 0.8}},
	})
	if put.StatusCode != http.StatusOK {
		t.Fatalf("joel put status = %d, want 200", put.StatusCode)
	}
	nicolePut := env.put(t, "/v1/leads", nicole.AccessToken, map[string]any{
		"leads": []map[string]any{{"kind": "topicQuery", "value": "secret topic", "weight": 0.6}},
	})
	if nicolePut.StatusCode != http.StatusOK {
		t.Fatalf("nicole put status = %d, want 200", nicolePut.StatusCode)
	}

	joelGet := env.get(t, "/v1/leads", joel.AccessToken)
	var joelLeads model.Leads
	decodeBody(t, joelGet, &joelLeads)
	if len(joelLeads.Leads) != 1 || joelLeads.Leads[0].Value != "@ada" {
		t.Fatalf("joel leads = %+v", joelLeads.Leads)
	}

	nicoleGet := env.get(t, "/v1/leads", nicole.AccessToken)
	var nicoleLeads model.Leads
	decodeBody(t, nicoleGet, &nicoleLeads)
	if len(nicoleLeads.Leads) != 1 || nicoleLeads.Leads[0].Value != "secret topic" {
		t.Fatalf("nicole leads = %+v", nicoleLeads.Leads)
	}

	overwrite := env.put(t, "/v1/leads", joel.AccessToken, map[string]any{
		"leads": []map[string]any{{"kind": "xHandle", "value": "@bob", "weight": 0.5}},
	})
	if overwrite.StatusCode != http.StatusOK {
		t.Fatalf("joel overwrite status = %d, want 200", overwrite.StatusCode)
	}
	nicoleGet = env.get(t, "/v1/leads", nicole.AccessToken)
	decodeBody(t, nicoleGet, &nicoleLeads)
	if len(nicoleLeads.Leads) != 1 || nicoleLeads.Leads[0].Value != "secret topic" {
		t.Fatalf("nicole leads after joel overwrite = %+v", nicoleLeads.Leads)
	}
}

func TestLeadsCuratorReadAndRoleMatrix(t *testing.T) {
	const (
		userKey    = "leads-user-key"
		curatorKey = "leads-curator-key"
		probeKey   = "leads-probe-key"
	)
	clock := &fakeClock{t: time.Date(2026, 12, 27, 6, 48, 0, 0, time.UTC)}
	mem := store.NewMemory()
	mem.SetNow(clock.Now)
	apiServer := NewServer(Options{
		Store: mem,
		Auth: auth.Middleware{
			APIKey:        userKey,
			CuratorAPIKey: curatorKey,
			ProbeAPIKey:   probeKey,
			UserID:        "joel",
		},
		Logger: slog.New(slog.NewTextHandler(io.Discard, nil)),
		Clock:  clock,
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	do := func(t *testing.T, method, token string, body any) *http.Response {
		t.Helper()
		var reader io.Reader
		if body != nil {
			raw, err := json.Marshal(body)
			if err != nil {
				t.Fatal(err)
			}
			reader = bytes.NewReader(raw)
		}
		req, err := http.NewRequest(method, srv.URL+"/v1/leads", reader)
		if err != nil {
			t.Fatal(err)
		}
		if body != nil {
			req.Header.Set("Content-Type", "application/json")
		}
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { resp.Body.Close() })
		return resp
	}

	seed := do(t, http.MethodPut, userKey, map[string]any{
		"leads": []map[string]any{{"kind": "xHandle", "value": "@ada", "weight": 0.91}},
	})
	if seed.StatusCode != http.StatusOK {
		t.Fatalf("user put status = %d, want 200", seed.StatusCode)
	}

	curatorGet := do(t, http.MethodGet, curatorKey, nil)
	if curatorGet.StatusCode != http.StatusOK {
		t.Fatalf("curator get status = %d, want 200", curatorGet.StatusCode)
	}
	var curatorLeads model.Leads
	decodeBody(t, curatorGet, &curatorLeads)
	if len(curatorLeads.Leads) != 1 || curatorLeads.Leads[0].Value != "@ada" {
		t.Fatalf("curator leads = %+v", curatorLeads.Leads)
	}

	curatorPut := do(t, http.MethodPut, curatorKey, map[string]any{
		"leads": []map[string]any{{"kind": "xHandle", "value": "@hijack", "weight": 1}},
	})
	if curatorPut.StatusCode != http.StatusForbidden {
		t.Fatalf("curator put status = %d, want 403", curatorPut.StatusCode)
	}

	for _, token := range []string{probeKey} {
		get := do(t, http.MethodGet, token, nil)
		if get.StatusCode != http.StatusForbidden {
			t.Fatalf("probe get status = %d, want 403", get.StatusCode)
		}
		put := do(t, http.MethodPut, token, map[string]any{"leads": []any{}})
		if put.StatusCode != http.StatusForbidden {
			t.Fatalf("probe put status = %d, want 403", put.StatusCode)
		}
	}

	unauth := do(t, http.MethodGet, "", nil)
	if unauth.StatusCode != http.StatusUnauthorized {
		t.Fatalf("unauthenticated get status = %d, want 401", unauth.StatusCode)
	}
	unauthPut := do(t, http.MethodPut, "", map[string]any{"leads": []any{}})
	if unauthPut.StatusCode != http.StatusUnauthorized {
		t.Fatalf("unauthenticated put status = %d, want 401", unauthPut.StatusCode)
	}

	still := do(t, http.MethodGet, userKey, nil)
	var listed model.Leads
	decodeBody(t, still, &listed)
	if len(listed.Leads) != 1 || listed.Leads[0].Value != "@ada" {
		t.Fatalf("user leads after forbidden writes = %+v", listed.Leads)
	}
}

func TestLeadsRejectsCapUnknownFieldsAndInvalidInput(t *testing.T) {
	env := newTestEnv(t, true)

	tooMany := make([]map[string]any, 0, 11)
	for i := 0; i < 11; i++ {
		tooMany = append(tooMany, map[string]any{
			"kind": "xHandle", "value": "user" + string(rune('a'+i)), "weight": 0.5,
		})
	}
	capResp := env.do(t, http.MethodPut, "/v1/leads", map[string]any{"leads": tooMany}, true)
	if capResp.StatusCode != http.StatusBadRequest {
		t.Fatalf("cap status = %d, want 400", capResp.StatusCode)
	}
	okCap := env.do(t, http.MethodPut, "/v1/leads", map[string]any{"leads": tooMany[:10]}, true)
	if okCap.StatusCode != http.StatusOK {
		t.Fatalf("max cap status = %d, want 200", okCap.StatusCode)
	}

	reject := func(t *testing.T, body any, want string) {
		t.Helper()
		resp := env.do(t, http.MethodPut, "/v1/leads", body, true)
		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("body %#v status = %d, want 400", body, resp.StatusCode)
		}
		if want == "" {
			return
		}
		var errBody map[string]string
		decodeBody(t, resp, &errBody)
		if !strings.Contains(errBody["error"], want) {
			t.Fatalf("error = %q, want substring %q", errBody["error"], want)
		}
	}

	reject(t, map[string]any{}, "leads is required")
	reject(t, map[string]any{"leads": []map[string]any{{"kind": "rssFeed", "value": "https://example.com/feed"}}}, "kind must be xHandle or topicQuery")
	reject(t, map[string]any{"leads": []map[string]any{{"kind": "xHandle", "value": "bad handle"}}}, "xHandle must be")
	reject(t, map[string]any{"leads": []map[string]any{{"kind": "xHandle", "value": "this_handle_is_too_long"}}}, "xHandle cannot exceed")
	reject(t, map[string]any{"leads": []map[string]any{{"kind": "topicQuery", "value": strings.Repeat("a", 129)}}}, "topicQuery cannot exceed")
	reject(t, map[string]any{"leads": []map[string]any{{"kind": "xHandle", "value": "@ada", "weight": 1.5}}}, "weight must be between 0 and 1")
	reject(t, map[string]any{"leads": []map[string]any{{"kind": "xHandle", "value": "@ada", "weight": -0.1}}}, "weight must be between 0 and 1")
	reject(t, map[string]any{"leads": []map[string]any{
		{"kind": "xHandle", "value": "@Ada"},
		{"kind": "xHandle", "value": "ada"},
	}}, "duplicate lead")
	reject(t, map[string]any{"leads": []map[string]any{{
		"kind": "xHandle", "value": "@ada", "expires_at": env.clock.Now().Add(-time.Minute).Format(time.RFC3339),
	}}}, "expires_at must be in the future")
	reject(t, map[string]any{"leads": []map[string]any{{
		"kind": "xHandle", "value": "@ada", "expires_at": env.clock.Now().Add(15 * 24 * time.Hour).Format(time.RFC3339),
	}}}, "expires_at cannot exceed max TTL")

	raw, err := json.Marshal(map[string]any{
		"leads": []map[string]any{{
			"kind": "xHandle", "value": "@ada", "engagement_history": []string{"opened"},
		}},
	})
	if err != nil {
		t.Fatal(err)
	}
	req, err := http.NewRequest(http.MethodPut, env.server.URL+"/v1/leads", bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+testAPIKey)
	unknown, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer unknown.Body.Close()
	if unknown.StatusCode != http.StatusBadRequest {
		t.Fatalf("unknown field status = %d, want 400", unknown.StatusCode)
	}

	topLevel, err := json.Marshal(map[string]any{
		"leads":  []any{},
		"events": []string{"dwell"},
	})
	if err != nil {
		t.Fatal(err)
	}
	req, err = http.NewRequest(http.MethodPut, env.server.URL+"/v1/leads", bytes.NewReader(topLevel))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+testAPIKey)
	unknownTop, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer unknownTop.Body.Close()
	if unknownTop.StatusCode != http.StatusBadRequest {
		t.Fatalf("unknown top-level field status = %d, want 400", unknownTop.StatusCode)
	}
}

func TestLeadsTTLExpiryFiltering(t *testing.T) {
	env := newTestEnv(t, true)
	expires := env.clock.Now().Add(2 * time.Hour)

	put := env.do(t, http.MethodPut, "/v1/leads", map[string]any{
		"leads": []map[string]any{
			{"kind": "xHandle", "value": "@ada", "weight": 0.8, "expires_at": expires.Format(time.RFC3339)},
			{"kind": "topicQuery", "value": "ttl topic", "weight": 0.7, "expires_at": env.clock.Now().Add(30 * time.Minute).Format(time.RFC3339)},
		},
	}, true)
	if put.StatusCode != http.StatusOK {
		t.Fatalf("put status = %d, want 200", put.StatusCode)
	}

	env.clock.Advance(time.Hour)
	mid := env.do(t, http.MethodGet, "/v1/leads", nil, true)
	var listed model.Leads
	decodeBody(t, mid, &listed)
	if len(listed.Leads) != 1 || listed.Leads[0].Value != "@ada" {
		t.Fatalf("mid-ttl leads = %+v, want only @ada", listed.Leads)
	}

	env.clock.Advance(2 * time.Hour)
	after := env.do(t, http.MethodGet, "/v1/leads", nil, true)
	decodeBody(t, after, &listed)
	if len(listed.Leads) != 0 {
		t.Fatalf("expired leads = %+v, want none", listed.Leads)
	}
}

func TestLeadsLogsOmitLeadValues(t *testing.T) {
	var logs bytes.Buffer
	clock := &fakeClock{t: time.Date(2026, 12, 27, 6, 48, 0, 0, time.UTC)}
	mem := store.NewMemory()
	mem.SetNow(clock.Now)
	apiServer := NewServer(Options{
		Store: mem,
		Auth: auth.Middleware{
			APIKey: testAPIKey,
			UserID: "joel",
		},
		Logger: slog.New(slog.NewTextHandler(&logs, nil)),
		Clock:  clock,
	})
	srv := httptest.NewServer(apiServer)
	t.Cleanup(srv.Close)

	secretHandle := "@zzsecrethandle"
	secretTopic := "confidential topic phrase"
	raw, err := json.Marshal(map[string]any{
		"leads": []map[string]any{
			{"kind": "xHandle", "value": secretHandle, "weight": 0.8},
			{"kind": "topicQuery", "value": secretTopic, "weight": 0.4},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	req, err := http.NewRequest(http.MethodPut, srv.URL+"/v1/leads", bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+testAPIKey)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("put status = %d, want 200", resp.StatusCode)
	}

	logged := logs.String()
	if strings.Contains(logged, secretHandle) || strings.Contains(logged, "zzsecrethandle") || strings.Contains(logged, secretTopic) {
		t.Fatalf("logs leaked lead values: %s", logged)
	}
	if strings.Contains(logged, testAPIKey) {
		t.Fatalf("logs leaked api key: %s", logged)
	}
}
