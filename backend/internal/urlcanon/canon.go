package urlcanon

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net"
	"net/url"
	"sort"
	"strings"
	"unicode/utf8"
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

type queryItem struct {
	name  string
	value *string
}

// Canonicalize normalizes a post URL so equivalent links hash to the same id.
// The rules match iOS CanonicalURL.key: URLComponents-style percent-decoding
// and re-encoding, valueless versus empty query values, and empty ports.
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

	host := asciiLower(u.Hostname())
	host = strings.TrimRight(host, ".")
	if host == "" {
		return "", fmt.Errorf("url host is required")
	}
	if !utf8.ValidString(host) {
		return "", fmt.Errorf("url host is not valid utf-8")
	}

	port := u.Port()
	if (scheme == "http" && port == "80") || (scheme == "https" && port == "443") {
		port = ""
	}

	query, err := parseCanonicalQuery(u.RawQuery)
	if err != nil {
		return "", err
	}

	path := u.Path
	if utf8.ValidString(path) {
		host, path, query = rewritePlatform(host, path, query)
		scheme, path = rewriteXStatus(scheme, host, port, path)
	} else {
		host, query = foldPlatformHost(host, query)
	}
	path = encodePath(cleanPath(path))
	encodedQuery := encodeQuery(stripTracking(query))

	var b strings.Builder
	b.WriteString(scheme)
	b.WriteString("://")
	b.WriteString(formatHost(host, port))
	b.WriteString(path)
	if encodedQuery != "" {
		b.WriteByte('?')
		b.WriteString(encodedQuery)
	}
	return b.String(), nil
}

// ID returns the hex SHA-256 of a canonical URL.
func ID(canonicalURL string) string {
	sum := sha256.Sum256([]byte(canonicalURL))
	return hex.EncodeToString(sum[:])
}

// foldPlatformHost applies host-only platform folds when the path is not valid
// UTF-8, so invalid path bytes cannot trigger youtu/shorts/X-status rewrites.
func foldPlatformHost(host string, query []queryItem) (string, []queryItem) {
	switch host {
	case "x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com", "www.x.com", "mobile.x.com":
		return "x.com", dropShareParams(query)
	case "www.youtube.com", "m.youtube.com", "youtube.com":
		return "youtube.com", query
	default:
		return host, query
	}
}

func rewritePlatform(host, path string, query []queryItem) (string, string, []queryItem) {
	switch host {
	case "x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com", "www.x.com", "mobile.x.com":
		host = "x.com"
		query = dropShareParams(query)
	case "youtu.be":
		id := strings.Trim(path, "/")
		if id != "" && !strings.Contains(id, "/") {
			host = "youtube.com"
			path = "/watch"
			query = replaceQueryValue(query, "v", id)
		}
	case "www.youtube.com", "m.youtube.com", "youtube.com":
		host = "youtube.com"
		if strings.HasPrefix(path, "/shorts/") {
			id := strings.TrimPrefix(path, "/shorts/")
			id = strings.Trim(id, "/")
			if id != "" && !strings.Contains(id, "/") {
				path = "/watch"
				query = replaceQueryValue(query, "v", id)
			}
		}
	}
	return host, path, query
}

// rewriteXStatus collapses X/Twitter status URLs onto https://x.com/i/status/<id>
// so /<handle>/status/<id>, /i/status/<id>, and /i/web/status/<id> share a key.
// Matching is limited to http(s) URLs whose default ports have already been
// stripped; a remaining port means the URL is left unchanged.
func rewriteXStatus(scheme, host, port, path string) (string, string) {
	if host != "x.com" || port != "" {
		return scheme, path
	}
	id, ok := xStatusID(path)
	if !ok {
		return scheme, path
	}
	return "https", "/i/status/" + id
}

func xStatusID(path string) (string, bool) {
	p := path
	if p == "" {
		p = "/"
	}
	for len(p) > 1 && strings.HasSuffix(p, "/") {
		p = p[:len(p)-1]
	}
	if !strings.HasPrefix(p, "/") {
		return "", false
	}
	parts := strings.Split(p[1:], "/")
	switch len(parts) {
	case 3:
		if parts[0] != "" && asciiEqualFold(parts[1], "status") && isTweetID(parts[2]) {
			return parts[2], true
		}
	case 4:
		if asciiEqualFold(parts[0], "i") && asciiEqualFold(parts[1], "web") &&
			asciiEqualFold(parts[2], "status") && isTweetID(parts[3]) {
			return parts[3], true
		}
	}
	return "", false
}

// asciiLower maps ASCII A–Z to a–z and leaves every other byte unchanged.
// Hosts use this instead of Unicode strings.ToLower so lookalikes such as
// U+0130 LATIN CAPITAL LETTER I WITH DOT ABOVE and U+212A KELVIN SIGN never
// fold onto twitter.com / x.com or ASCII k.
func asciiLower(s string) string {
	var b []byte
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c >= 'A' && c <= 'Z' {
			if b == nil {
				b = []byte(s)
			}
			b[i] = c + ('a' - 'A')
		}
	}
	if b == nil {
		return s
	}
	return string(b)
}

// asciiEqualFold reports whether s and t are equal under ASCII-only case
// folding. Unicode folds such as U+017F LATIN SMALL LETTER LONG S are rejected
// so Go, Swift, and Lean agree on X status path matching.
func asciiEqualFold(s, t string) bool {
	if len(s) != len(t) {
		return false
	}
	for i := 0; i < len(s); i++ {
		a, b := s[i], t[i]
		if a >= 'A' && a <= 'Z' {
			a += 'a' - 'A'
		}
		if b >= 'A' && b <= 'Z' {
			b += 'a' - 'A'
		}
		if a != b {
			return false
		}
	}
	return true
}

// isTweetID accepts a non-empty ASCII digit string whose length fits a uint64
// snowflake id (at most 20 digits).
func isTweetID(id string) bool {
	if id == "" || len(id) > 20 {
		return false
	}
	for i := 0; i < len(id); i++ {
		c := id[i]
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

func dropShareParams(query []queryItem) []queryItem {
	cleaned := make([]queryItem, 0, len(query))
	for _, item := range query {
		lower := strings.ToLower(item.name)
		if lower == "s" || lower == "t" {
			continue
		}
		cleaned = append(cleaned, item)
	}
	return cleaned
}

func replaceQueryValue(query []queryItem, name, value string) []queryItem {
	cleaned := make([]queryItem, 0, len(query)+1)
	for _, item := range query {
		if item.name == name {
			continue
		}
		cleaned = append(cleaned, item)
	}
	v := value
	return append(cleaned, queryItem{name: name, value: &v})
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

func stripTracking(query []queryItem) []queryItem {
	if len(query) == 0 {
		return query
	}
	cleaned := make([]queryItem, 0, len(query))
	for _, item := range query {
		lower := strings.ToLower(item.name)
		if _, drop := trackingParams[lower]; drop {
			continue
		}
		if strings.HasPrefix(lower, "utm_") {
			continue
		}
		cleaned = append(cleaned, item)
	}
	return cleaned
}

// parseCanonicalQuery parses a URL query the way URLComponents.queryItems does:
// '&' separates items, the first '=' separates name from value, '+' is literal,
// valueless items stay distinct from empty values, and invalid escapes fail.
func parseCanonicalQuery(rawQuery string) ([]queryItem, error) {
	if rawQuery == "" {
		return nil, nil
	}
	parts := strings.Split(rawQuery, "&")
	items := make([]queryItem, 0, len(parts))
	for _, part := range parts {
		if part == "" {
			continue
		}
		name, value, hasValue := strings.Cut(part, "=")
		decodedName, err := url.PathUnescape(name)
		if err != nil {
			return nil, fmt.Errorf("invalid url query: %w", err)
		}
		if !hasValue {
			items = append(items, queryItem{name: decodedName})
			continue
		}
		decodedValue, err := url.PathUnescape(value)
		if err != nil {
			return nil, fmt.Errorf("invalid url query: %w", err)
		}
		items = append(items, queryItem{name: decodedName, value: &decodedValue})
	}
	return items, nil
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

func encodePath(path string) string {
	return percentEncode(path, isPathSafe)
}

func encodeQuery(query []queryItem) string {
	if len(query) == 0 {
		return ""
	}
	sort.SliceStable(query, func(i, j int) bool {
		if query[i].name != query[j].name {
			return query[i].name < query[j].name
		}
		return queryValue(query[i]) < queryValue(query[j])
	})

	var b strings.Builder
	for i, item := range query {
		if i > 0 {
			b.WriteByte('&')
		}
		b.WriteString(percentEncode(item.name, isQuerySafe))
		if item.value != nil {
			b.WriteByte('=')
			b.WriteString(percentEncode(*item.value, isQuerySafe))
		}
	}
	return b.String()
}

func queryValue(item queryItem) string {
	if item.value == nil {
		return ""
	}
	return *item.value
}

func percentEncode(s string, safe func(byte) bool) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if safe(c) {
			b.WriteByte(c)
			continue
		}
		fmt.Fprintf(&b, "%%%02X", c)
	}
	return b.String()
}

func isUnreserved(c byte) bool {
	return (c >= 'A' && c <= 'Z') ||
		(c >= 'a' && c <= 'z') ||
		(c >= '0' && c <= '9') ||
		c == '-' || c == '.' || c == '_' || c == '~'
}

func isPathSafe(c byte) bool {
	return isUnreserved(c) || c == '/' || c == ':' || c == '@' ||
		c == '!' || c == '$' || c == '&' || c == '\'' ||
		c == '(' || c == ')' || c == '*' || c == '+' ||
		c == ',' || c == ';' || c == '='
}

// isQuerySafe matches URLComponents query-item encoding: query-allowed
// characters except the '&' and '=' delimiters.
func isQuerySafe(c byte) bool {
	return isUnreserved(c) || c == '/' || c == '?' || c == ':' || c == '@' ||
		c == '!' || c == '$' || c == '\'' ||
		c == '(' || c == ')' || c == '*' || c == '+' ||
		c == ',' || c == ';'
}
