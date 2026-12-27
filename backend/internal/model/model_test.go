package model

import (
	"encoding/json"
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestAllowedPlatformsIncludesHackerNews(t *testing.T) {
	t.Parallel()

	if PlatformHackerNews != "hackernews" {
		t.Fatalf("PlatformHackerNews = %q, want hackernews", PlatformHackerNews)
	}
	if _, ok := AllowedPlatforms[PlatformHackerNews]; !ok {
		t.Fatal("AllowedPlatforms missing hackernews")
	}
	if _, ok := AllowedPlatforms["myspace"]; ok {
		t.Fatal("AllowedPlatforms should reject unknown platforms")
	}
}

func TestAllowedPlatformsIncludesJack(t *testing.T) {
	t.Parallel()

	if PlatformJack != "jack" {
		t.Fatalf("PlatformJack = %q, want jack", PlatformJack)
	}
	if _, ok := AllowedPlatforms[PlatformJack]; !ok {
		t.Fatal("AllowedPlatforms missing jack")
	}
	for _, platform := range []string{PlatformX, PlatformYouTube, PlatformRSS, PlatformInstagram, PlatformTikTok, PlatformWeb, PlatformHackerNews} {
		if _, ok := AllowedPlatforms[platform]; !ok {
			t.Fatalf("AllowedPlatforms missing existing platform %q", platform)
		}
	}
}

func TestPostJSONOmitsEmptyRichContentFields(t *testing.T) {
	t.Parallel()

	raw, err := json.Marshal(Post{
		ID:           "abc",
		Platform:     PlatformX,
		URL:          "https://example.com/p",
		AuthorName:   "Ada",
		AuthorHandle: "@ada",
		Summary:      "takeaway",
		Tags:         []string{},
		PublishedAt:  time.Date(2026, 12, 25, 12, 0, 0, 0, time.UTC),
		CuratedAt:    time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC),
	})
	if err != nil {
		t.Fatal(err)
	}
	got := string(raw)
	for _, field := range []string{`"body"`, `"author_avatar_url"`, `"media_urls"`, `"expires_at"`} {
		if strings.Contains(got, field) {
			t.Fatalf("omitted field %s present in %s", field, got)
		}
	}
}

func TestPostJSONFormatsExpiresAt(t *testing.T) {
	t.Parallel()

	expires := time.Date(2027, 1, 2, 1, 0, 0, 0, time.UTC)
	raw, err := json.Marshal(Post{
		ID:           "abc",
		Platform:     PlatformJack,
		URL:          "https://example.com/jack",
		AuthorName:   "Ada",
		AuthorHandle: "@ada",
		Summary:      "takeaway",
		Tags:         []string{},
		PublishedAt:  time.Date(2026, 12, 25, 12, 0, 0, 0, time.UTC),
		CuratedAt:    time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC),
		ExpiresAt:    &expires,
	})
	if err != nil {
		t.Fatal(err)
	}
	var decoded map[string]any
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatal(err)
	}
	if decoded["expires_at"] != "2027-01-02T01:00:00Z" {
		t.Fatalf("expires_at = %#v, want RFC3339 UTC", decoded["expires_at"])
	}
}

func TestPostJSONIncludesRichContentFields(t *testing.T) {
	t.Parallel()

	raw, err := json.Marshal(Post{
		ID:              "abc",
		Platform:        PlatformHackerNews,
		URL:             "https://news.ycombinator.com/item?id=1",
		AuthorName:      "Ada",
		AuthorHandle:    "ada",
		Summary:         "takeaway",
		Body:            "full post text",
		AuthorAvatarURL: "https://cdn.example.com/ada.png",
		MediaURLs:       []string{"https://cdn.example.com/a.png"},
		Tags:            []string{},
		PublishedAt:     time.Date(2026, 12, 25, 12, 0, 0, 0, time.UTC),
		CuratedAt:       time.Date(2026, 12, 26, 1, 0, 0, 0, time.UTC),
	})
	if err != nil {
		t.Fatal(err)
	}

	var decoded map[string]any
	if err := json.Unmarshal(raw, &decoded); err != nil {
		t.Fatal(err)
	}
	if decoded["body"] != "full post text" {
		t.Fatalf("body = %#v", decoded["body"])
	}
	if decoded["author_avatar_url"] != "https://cdn.example.com/ada.png" {
		t.Fatalf("author_avatar_url = %#v", decoded["author_avatar_url"])
	}
	media, ok := decoded["media_urls"].([]any)
	if !ok || len(media) != 1 || media[0] != "https://cdn.example.com/a.png" {
		t.Fatalf("media_urls = %#v", decoded["media_urls"])
	}
}

func TestPostFirestoreTagsMatchJSON(t *testing.T) {
	t.Parallel()

	want := map[string]string{
		"Body":            `json:"body,omitempty" firestore:"body,omitempty"`,
		"AuthorAvatarURL": `json:"author_avatar_url,omitempty" firestore:"author_avatar_url,omitempty"`,
		"MediaURLs":       `json:"media_urls,omitempty" firestore:"media_urls,omitempty"`,
		"ExpiresAt":       `json:"expires_at,omitempty" firestore:"expires_at,omitempty"`,
	}
	typ := reflect.TypeOf(Post{})
	for name, tag := range want {
		field, ok := typ.FieldByName(name)
		if !ok {
			t.Fatalf("Post missing field %s", name)
		}
		if string(field.Tag) != tag {
			t.Fatalf("%s tag = %q, want %q", name, field.Tag, tag)
		}
	}
}
