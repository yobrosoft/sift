package urlcanon

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net"
	"net/url"
	"sort"
	"strings"
)

var trackingParams = map[string]struct{}{
	"fbclid":      {},
	"gclid":       {},
	"gclsrc":      {},
	"dclid":       {},
	"msclkid":     {},
	"mc_cid":      {},
	"mc_eid":      {},
	"igshid":      {},
	"igsh":        {},
	"si":          {},
	"feature":     {},
	"ref":         {},
	"ref_src":     {},
	"ref_url":     {},
	"_hsenc":      {},
	"_hsmi":       {},
	"mkt_tok":     {},
	"oly_anon_id": {},
	"oly_enc_id":  {},
	"vero_conv":   {},
	"vero_id":     {},
	"wickedid":    {},
	"yclid":       {},
	"_openstat":   {},
	"spm":         {},
	"scm":         {},
}

// Canonicalize normalizes a post URL so equivalent links hash to the same id.
func Canonicalize(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return "", fmt.Errorf("url is required")
	}

	u, err := url.Parse(raw)
	if err != nil {
		return "", fmt.Errorf("invalid url: %w", err)
	}
	if u.Scheme == "" || u.Host == "" {
		return "", fmt.Errorf("url must be absolute with a scheme and host")
	}

	scheme := strings.ToLower(u.Scheme)
	if scheme != "http" && scheme != "https" {
		return "", fmt.Errorf("url scheme must be http or https")
	}
	u.Scheme = scheme

	host := strings.ToLower(u.Hostname())
	host = strings.TrimSuffix(host, ".")
	if host == "" {
		return "", fmt.Errorf("url host is required")
	}

	port := u.Port()
	if (scheme == "http" && port == "80") || (scheme == "https" && port == "443") {
		port = ""
	}

	query, err := parseCanonicalQuery(u.RawQuery)
	if err != nil {
		return "", err
	}

	originalPath := u.Path
	originalRawPath := u.EscapedPath()
	host, path, query := rewritePlatform(host, originalPath, query)
	u.Host = formatHost(host, port)

	path = cleanPath(path)
	setCanonicalPath(u, path, originalPath, originalRawPath)
	u.Fragment = ""
	u.RawFragment = ""
	u.User = nil
	u.RawQuery = encodeQuery(stripTracking(query))

	return u.String(), nil
}

func setCanonicalPath(u *url.URL, path, originalPath, originalRawPath string) {
	u.Path = path
	u.RawPath = ""
	if path != cleanPath(originalPath) || originalRawPath == "" {
		return
	}
	raw := originalRawPath
	if path != "/" {
		raw = strings.TrimRight(raw, "/")
		if raw == "" {
			raw = "/"
		}
	}
	if raw != u.EscapedPath() {
		u.RawPath = raw
	}
}

// ID returns the hex SHA-256 of a canonical URL.
func ID(canonicalURL string) string {
	sum := sha256.Sum256([]byte(canonicalURL))
	return hex.EncodeToString(sum[:])
}

func rewritePlatform(host, path string, query url.Values) (string, string, url.Values) {
	switch host {
	case "x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com", "www.x.com", "mobile.x.com":
		host = "x.com"
		if query != nil {
			query.Del("s")
			query.Del("t")
		}
	case "youtu.be":
		id := strings.Trim(path, "/")
		if id != "" && !strings.Contains(id, "/") {
			host = "youtube.com"
			path = "/watch"
			if query == nil {
				query = url.Values{}
			}
			query.Set("v", id)
		}
	case "www.youtube.com", "m.youtube.com", "youtube.com":
		host = "youtube.com"
		if strings.HasPrefix(path, "/shorts/") {
			id := strings.TrimPrefix(path, "/shorts/")
			id = strings.Trim(id, "/")
			if id != "" && !strings.Contains(id, "/") {
				path = "/watch"
				if query == nil {
					query = url.Values{}
				}
				query.Set("v", id)
			}
		}
	}
	return host, path, query
}

func cleanPath(path string) string {
	if path == "" {
		return "/"
	}
	if path != "/" {
		path = strings.TrimRight(path, "/")
		if path == "" {
			return "/"
		}
	}
	return path
}

func stripTracking(query url.Values) url.Values {
	if len(query) == 0 {
		return query
	}
	cleaned := url.Values{}
	for key, values := range query {
		lower := strings.ToLower(key)
		if _, drop := trackingParams[lower]; drop {
			continue
		}
		if strings.HasPrefix(lower, "utm_") {
			continue
		}
		cleaned[key] = values
	}
	return cleaned
}

// parseCanonicalQuery parses a URL query without dropping malformed input.
// Semicolons are treated as delimiters so values are preserved, and invalid
// percent-encoding is rejected instead of collapsing the query to empty.
func parseCanonicalQuery(rawQuery string) (url.Values, error) {
	if rawQuery == "" {
		return url.Values{}, nil
	}
	values, err := url.ParseQuery(strings.ReplaceAll(rawQuery, ";", "&"))
	if err != nil {
		return nil, fmt.Errorf("invalid url query: %w", err)
	}
	return values, nil
}

func formatHost(host, port string) string {
	if port != "" {
		return net.JoinHostPort(host, port)
	}
	if ip := net.ParseIP(host); ip != nil && ip.To4() == nil {
		return "[" + host + "]"
	}
	return host
}

func encodeQuery(query url.Values) string {
	if len(query) == 0 {
		return ""
	}
	keys := make([]string, 0, len(query))
	for key := range query {
		keys = append(keys, key)
	}
	sort.Strings(keys)

	var b strings.Builder
	for _, key := range keys {
		values := append([]string(nil), query[key]...)
		sort.Strings(values)
		for _, value := range values {
			if b.Len() > 0 {
				b.WriteByte('&')
			}
			b.WriteString(url.QueryEscape(key))
			b.WriteByte('=')
			b.WriteString(url.QueryEscape(value))
		}
	}
	return b.String()
}
