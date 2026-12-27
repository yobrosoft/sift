package api

import (
	"fmt"
	"math"
	"net/http"
	"sort"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/yobrosoft/sift/backend/internal/model"
)

const (
	maxXHandleLen     = 15
	maxTopicQueryRune = 128
	minLeadWeight     = 0.0
	maxLeadWeight     = 1.0
)

type putLeadsRequest struct {
	Leads *[]leadInput `json:"leads"`
}

type leadInput struct {
	Kind      string     `json:"kind"`
	Value     string     `json:"value"`
	Weight    *float64   `json:"weight"`
	ExpiresAt *time.Time `json:"expires_at"`
}

func (s *Server) handleGetLeads(w http.ResponseWriter, r *http.Request) {
	userID, ok := s.userID(r)
	if !ok {
		writeError(w, http.StatusInternalServerError, "missing user context")
		return
	}

	doc, err := s.store.GetLeads(r.Context(), userID)
	if err != nil {
		s.logger.Error("get leads", "error", err, "user_id", userID)
		writeError(w, http.StatusInternalServerError, "failed to read leads")
		return
	}
	writeJSON(w, http.StatusOK, doc)
}

func (s *Server) handlePutLeads(w http.ResponseWriter, r *http.Request) {
	userID, ok := s.userID(r)
	if !ok {
		writeError(w, http.StatusInternalServerError, "missing user context")
		return
	}

	var req putLeadsRequest
	if !decodeJSONStrict(w, r, &req) {
		return
	}
	if req.Leads == nil {
		writeError(w, http.StatusBadRequest, "leads is required")
		return
	}
	if len(*req.Leads) > model.MaxActiveLeads {
		writeError(w, http.StatusBadRequest, fmt.Sprintf("leads cannot exceed %d items", model.MaxActiveLeads))
		return
	}

	now := s.clock.Now().UTC().Truncate(time.Second)
	normalized, err := normalizeLeads(*req.Leads, now, s.leadTTL, s.leadMaxTTL)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}

	doc, err := s.store.PutLeads(r.Context(), userID, normalized, now)
	if err != nil {
		s.logger.Error("put leads", "error", err, "user_id", userID)
		writeError(w, http.StatusInternalServerError, "failed to save leads")
		return
	}
	writeJSON(w, http.StatusOK, doc)
}

func normalizeLeads(in []leadInput, now time.Time, defaultTTL, maxTTL time.Duration) ([]model.Lead, error) {
	if defaultTTL <= 0 {
		defaultTTL = 7 * 24 * time.Hour
	}
	if maxTTL <= 0 {
		maxTTL = 14 * 24 * time.Hour
	}

	out := make([]model.Lead, 0, len(in))
	seen := make(map[string]struct{}, len(in))
	for i, item := range in {
		lead, err := normalizeLead(item, now, defaultTTL, maxTTL)
		if err != nil {
			return nil, fmt.Errorf("leads[%d]: %s", i, err.Error())
		}
		key := lead.Kind + "\x00" + strings.ToLower(lead.Value)
		if _, exists := seen[key]; exists {
			return nil, fmt.Errorf("leads[%d]: duplicate lead", i)
		}
		seen[key] = struct{}{}
		out = append(out, lead)
	}

	sort.Slice(out, func(i, j int) bool {
		if out[i].Weight != out[j].Weight {
			return out[i].Weight > out[j].Weight
		}
		if out[i].Kind != out[j].Kind {
			return out[i].Kind < out[j].Kind
		}
		return out[i].Value < out[j].Value
	})
	return out, nil
}

func normalizeLead(in leadInput, now time.Time, defaultTTL, maxTTL time.Duration) (model.Lead, error) {
	kind := strings.TrimSpace(in.Kind)
	if _, ok := model.AllowedLeadKinds[kind]; !ok {
		return model.Lead{}, fmt.Errorf("kind must be xHandle or topicQuery")
	}

	var (
		value string
		err   error
	)
	switch kind {
	case model.LeadKindXHandle:
		value, err = normalizeXHandle(in.Value)
	case model.LeadKindTopicQuery:
		value, err = normalizeTopicQuery(in.Value)
	}
	if err != nil {
		return model.Lead{}, err
	}

	weight := maxLeadWeight
	if in.Weight != nil {
		weight = *in.Weight
	}
	if math.IsNaN(weight) || math.IsInf(weight, 0) || weight < minLeadWeight || weight > maxLeadWeight {
		return model.Lead{}, fmt.Errorf("weight must be between 0 and 1")
	}

	expiresAt := now.Add(defaultTTL).UTC()
	if in.ExpiresAt != nil && !in.ExpiresAt.IsZero() {
		expiresAt = in.ExpiresAt.UTC().Truncate(time.Second)
		if !expiresAt.After(now) {
			return model.Lead{}, fmt.Errorf("expires_at must be in the future")
		}
		if expiresAt.After(now.Add(maxTTL)) {
			return model.Lead{}, fmt.Errorf("expires_at cannot exceed max TTL")
		}
	}

	return model.Lead{
		ID:        kind + ":" + strings.ToLower(value),
		Kind:      kind,
		Value:     value,
		Weight:    weight,
		ExpiresAt: expiresAt,
	}, nil
}

func normalizeXHandle(raw string) (string, error) {
	handle := strings.TrimSpace(raw)
	handle = strings.TrimPrefix(handle, "@")
	if handle == "" {
		return "", fmt.Errorf("xHandle value is required")
	}
	if utf8.RuneCountInString(handle) > maxXHandleLen {
		return "", fmt.Errorf("xHandle cannot exceed %d characters", maxXHandleLen)
	}
	for _, r := range handle {
		if r > unicode.MaxASCII || !(unicode.IsLetter(r) || unicode.IsDigit(r) || r == '_') {
			return "", fmt.Errorf("xHandle must be 1-%d letters, digits, or underscores", maxXHandleLen)
		}
	}
	return "@" + strings.ToLower(handle), nil
}

func normalizeTopicQuery(raw string) (string, error) {
	query := strings.Join(strings.Fields(raw), " ")
	if query == "" {
		return "", fmt.Errorf("topicQuery value is required")
	}
	if utf8.RuneCountInString(query) > maxTopicQueryRune {
		return "", fmt.Errorf("topicQuery cannot exceed %d characters", maxTopicQueryRune)
	}
	for _, r := range query {
		if unicode.IsControl(r) {
			return "", fmt.Errorf("topicQuery must not contain control characters")
		}
	}
	return query, nil
}
