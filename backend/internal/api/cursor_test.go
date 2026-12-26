package api

import (
	"testing"
	"time"

	"github.com/yobrosoft/sift/backend/internal/store"
)

func TestCursorRoundTrip(t *testing.T) {
	t.Parallel()

	in := store.FeedCursor{
		CuratedAt: time.Date(2026, 12, 26, 1, 2, 3, 0, time.UTC),
		ID:        "abc123",
	}
	encoded := encodeCursor(in)
	out, err := decodeCursor(encoded)
	if err != nil {
		t.Fatal(err)
	}
	if out == nil || out.ID != in.ID || !out.CuratedAt.Equal(in.CuratedAt) {
		t.Fatalf("decoded = %+v, want %+v", out, in)
	}
}

func TestDecodeCursorRejectsGarbage(t *testing.T) {
	t.Parallel()

	if _, err := decodeCursor("not-a-cursor"); err == nil {
		t.Fatal("expected invalid cursor error")
	}
}
