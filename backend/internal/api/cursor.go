package api

import (
	"encoding/base64"
	"fmt"
	"strings"
	"time"

	"github.com/yobrosoft/sift/backend/internal/store"
)

func encodeCursor(c store.FeedCursor) string {
	raw := c.CuratedAt.UTC().Format(time.RFC3339Nano) + "|" + c.ID
	return base64.RawURLEncoding.EncodeToString([]byte(raw))
}

func decodeCursor(raw string) (*store.FeedCursor, error) {
	if raw == "" {
		return nil, nil
	}
	decoded, err := base64.RawURLEncoding.DecodeString(raw)
	if err != nil {
		return nil, fmt.Errorf("invalid cursor")
	}
	parts := strings.SplitN(string(decoded), "|", 2)
	if len(parts) != 2 || parts[0] == "" || parts[1] == "" {
		return nil, fmt.Errorf("invalid cursor")
	}
	ts, err := time.Parse(time.RFC3339Nano, parts[0])
	if err != nil {
		return nil, fmt.Errorf("invalid cursor")
	}
	return &store.FeedCursor{CuratedAt: ts.UTC(), ID: parts[1]}, nil
}
