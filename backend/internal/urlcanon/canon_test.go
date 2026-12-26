package urlcanon

import "testing"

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
			name: "rewrites twitter hosts to x.com",
			in:   "https://twitter.com/joel/status/1/",
			want: "https://x.com/joel/status/1",
		},
		{
			name: "strips x.com share params",
			in:   "https://x.com/joel/status/99?s=20&t=sharetoken",
			want: "https://x.com/joel/status/99",
		},
		{
			name: "preserves percent-encoded slash in path",
			in:   "https://example.com/a%2Fb",
			want: "https://example.com/a%2Fb",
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
	if a != b {
		t.Fatalf("canonical urls differ: %q vs %q", a, b)
	}
	if ID(a) != ID(b) {
		t.Fatal("equivalent urls produced different ids")
	}
	if len(ID(a)) != 64 {
		t.Fatalf("id length = %d, want 64", len(ID(a)))
	}
}
