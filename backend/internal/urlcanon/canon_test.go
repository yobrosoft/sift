package urlcanon

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestCanonicalize(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name    string
		in      string
		want    string
		wantErr bool
	}{
		{
			name: "lowercases scheme and host and strips trailing slash",
			in:   "HTTPS://Example.COM/Path/",
			want: "https://example.com/Path",
		},
		{
			name: "strips default https port, fragment, and tracking params",
			in:   "https://example.com:443/a?utm_source=x&b=2&a=1#section",
			want: "https://example.com/a?a=1&b=2",
		},
		{
			name: "rewrites twitter hosts to x.com status id",
			in:   "https://twitter.com/joel/status/1/",
			want: "https://x.com/i/status/1",
		},
		{
			name: "strips x.com share params and canonicalizes status id",
			in:   "https://x.com/joel/status/99?s=20&t=sharetoken",
			want: "https://x.com/i/status/99",
		},
		{
			name: "rewrites i/status fallback to the same status key",
			in:   "https://x.com/i/status/99",
			want: "https://x.com/i/status/99",
		},
		{
			name: "rewrites i/web/status links",
			in:   "https://mobile.twitter.com/i/web/status/99/",
			want: "https://x.com/i/status/99",
		},
		{
			name: "rewrites http x status urls to https",
			in:   "http://www.x.com/joel/status/99",
			want: "https://x.com/i/status/99",
		},
		{
			name: "leaves x profile urls unchanged",
			in:   "https://x.com/jack",
			want: "https://x.com/jack",
		},
		{
			name: "leaves non-numeric status ids unchanged",
			in:   "https://x.com/i/status/abc",
			want: "https://x.com/i/status/abc",
		},
		{
			name: "leaves status subpaths unchanged",
			in:   "https://x.com/jack/status/20/photo/1",
			want: "https://x.com/jack/status/20/photo/1",
		},
		{
			name: "leaves custom x.com ports unchanged",
			in:   "https://x.com:8080/jack/status/20",
			want: "https://x.com:8080/jack/status/20",
		},
		{
			name: "does not unicode-fold long s into status",
			in:   "https://x.com/jack/%C5%BFtatus/20",
			want: "https://x.com/jack/%C5%BFtatus/20",
		},
		{
			name: "rewrites combining-mark handles by tweet id",
			in:   "https://x.com/%CC%81jack/status/20",
			want: "https://x.com/i/status/20",
		},
		{
			name: "percent-decodes slash in path",
			in:   "https://example.com/a%2Fb",
			want: "https://example.com/a/b",
		},
		{
			name: "preserves percent-encoded space in path",
			in:   "https://example.com/a%20b/",
			want: "https://example.com/a%20b",
		},
		{
			name: "expands youtu.be links",
			in:   "https://youtu.be/abc123?si=sharetoken",
			want: "https://youtube.com/watch?v=abc123",
		},
		{
			name: "rewrites youtube shorts",
			in:   "https://www.youtube.com/shorts/xyz?feature=share",
			want: "https://youtube.com/watch?v=xyz",
		},
		{
			name:    "rejects relative urls",
			in:      "/just/a/path",
			wantErr: true,
		},
		{
			name:    "rejects non-http schemes",
			in:      "ftp://example.com/file",
			wantErr: true,
		},
		{
			name: "keeps semicolon as query data",
			in:   "https://example.com/p?a=1;b=2",
			want: "https://example.com/p?a=1;b%3D2",
		},
		{
			name:    "rejects invalid percent-encoded query",
			in:      "https://example.com/p?a=%ZZ",
			wantErr: true,
		},
		{
			name:    "rejects invalid utf-8 host",
			in:      "https://%C3.com/a",
			wantErr: true,
		},
		{
			name:    "rejects ascii percent-escape in host",
			in:      "https://%41.com/a",
			wantErr: true,
		},
		{
			name: "keeps invalid utf-8 path bytes",
			in:   "https://example.com/%C3",
			want: "https://example.com/%C3",
		},
		{
			name: "skips x status rewrite on invalid utf-8 path",
			in:   "https://twitter.com/%FF/status/20",
			want: "https://x.com/%FF/status/20",
		},
		{
			name: "strips fragment before hash-routed query",
			in:   "https://example.com/#/page?id=1",
			want: "https://example.com/",
		},
		{
			name: "encodes unicode youtu id as utf-8",
			in:   "https://youtu.be/é",
			want: "https://youtube.com/watch?v=%C3%A9",
		},
		{
			name: "does not unicode-fold dotted I onto twitter",
			in:   "https://TWİTTER.com/jack/status/20",
			want: "https://twİtter.com/jack/status/20",
		},
		{
			name: "does not unicode-fold percent-encoded dotted I onto twitter",
			in:   "https://tw%C4%B0tter.com/a",
			want: "https://twİtter.com/a",
		},
		{
			name: "does not unicode-fold Kelvin sign onto ASCII k",
			in:   "https://K.example.com/a",
			want: "https://K.example.com/a",
		},
		{
			name: "does not unicode-fold percent-encoded Kelvin sign",
			in:   "https://%E2%84%AA.example.com/a",
			want: "https://K.example.com/a",
		},
		{
			name: "ascii-lowercases mixed-case host and strips trailing dot",
			in:   "https://Twitter.COM./jack/status/20",
			want: "https://x.com/i/status/20",
		},
		{
			name: "preserves brackets on portless ipv6 hosts",
			in:   "http://[::1]/",
			want: "http://[::1]/",
		},
		{
			name: "strips default port and keeps ipv6 brackets",
			in:   "http://[::1]:80/path/",
			want: "http://[::1]/path",
		},
		{
			name: "keeps ipv6 host with non-default port",
			in:   "http://[::1]:8080/",
			want: "http://[::1]:8080/",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			got, err := Canonicalize(tt.in)
			if tt.wantErr {
				if err == nil {
					t.Fatalf("Canonicalize(%q) unexpectedly succeeded: %s", tt.in, got)
				}
				return
			}
			if err != nil {
				t.Fatalf("Canonicalize(%q) error: %v", tt.in, err)
			}
			if got != tt.want {
				t.Fatalf("Canonicalize(%q) = %q, want %q", tt.in, got, tt.want)
			}
		})
	}
}

func TestIDStableForEquivalentURLs(t *testing.T) {
	t.Parallel()

	a, err := Canonicalize("https://twitter.com/joel/status/99?s=20")
	if err != nil {
		t.Fatal(err)
	}
	b, err := Canonicalize("https://x.com/joel/status/99?s=20&t=sharetoken")
	if err != nil {
		t.Fatal(err)
	}
	c, err := Canonicalize("https://x.com/i/status/99")
	if err != nil {
		t.Fatal(err)
	}
	if a != b || a != c {
		t.Fatalf("canonical urls differ: %q vs %q vs %q", a, b, c)
	}
	if a != "https://x.com/i/status/99" {
		t.Fatalf("canonical url = %q, want https://x.com/i/status/99", a)
	}
	if ID(a) != ID(b) {
		t.Fatal("equivalent urls produced different ids")
	}
	if len(ID(a)) != 64 {
		t.Fatalf("id length = %d, want 64", len(ID(a)))
	}
}

func TestCanonicalizeDoesNotCollapseDistinctQueries(t *testing.T) {
	t.Parallel()

	plain, err := Canonicalize("https://example.com/p")
	if err != nil {
		t.Fatal(err)
	}
	semi, err := Canonicalize("https://example.com/p?a=1;b=2")
	if err != nil {
		t.Fatal(err)
	}
	if plain == semi {
		t.Fatalf("semicolon query collapsed onto %q", plain)
	}
	amp, err := Canonicalize("https://example.com/p?a=1&b=2")
	if err != nil {
		t.Fatal(err)
	}
	if semi == amp {
		t.Fatalf("semicolon query collapsed onto ampersand form %q", amp)
	}
}

func TestCanonicalizeSharedFixture(t *testing.T) {
	t.Parallel()

	path := filepath.Join("..", "..", "..", "testdata", "canonical_urls.json")
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read shared fixture: %v", err)
	}

	var fixture struct {
		Cases []struct {
			Name      string  `json:"name"`
			Category  string  `json:"category"`
			Input     string  `json:"input"`
			Canonical *string `json:"canonical"`
		} `json:"cases"`
	}
	if err := json.Unmarshal(raw, &fixture); err != nil {
		t.Fatalf("decode shared fixture: %v", err)
	}
	if len(fixture.Cases) == 0 {
		t.Fatal("shared fixture has no cases")
	}

	for _, tc := range fixture.Cases {
		t.Run(tc.Name, func(t *testing.T) {
			t.Parallel()
			got, err := Canonicalize(tc.Input)
			if tc.Canonical == nil {
				if err == nil {
					t.Fatalf("Canonicalize(%q) unexpectedly succeeded: %s", tc.Input, got)
				}
				return
			}
			if err != nil {
				t.Fatalf("Canonicalize(%q) error: %v", tc.Input, err)
			}
			if got != *tc.Canonical {
				t.Fatalf("Canonicalize(%q) = %q, want %q", tc.Input, got, *tc.Canonical)
			}
			again, err := Canonicalize(got)
			if err != nil {
				t.Fatalf("Canonicalize(%q) idempotence error: %v", got, err)
			}
			if again != got {
				t.Fatalf("Canonicalize not idempotent for %q: %q then %q", tc.Input, got, again)
			}
		})
	}
}
