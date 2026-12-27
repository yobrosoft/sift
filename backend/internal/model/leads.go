package model

import (
	"encoding/json"
	"time"
)

const (
	LeadKindXHandle    = "xHandle"
	LeadKindTopicQuery = "topicQuery"

	// MaxActiveLeads is the hard cap on synced top-scored X leads per user.
	MaxActiveLeads = 10
)

// AllowedLeadKinds is the set of lead kinds that may be persisted. Raw
// engagement history and zero-cost on-device kinds are rejected.
var AllowedLeadKinds = map[string]struct{}{
	LeadKindXHandle:    {},
	LeadKindTopicQuery: {},
}

// Lead is a top-scored X expansion lead stored under users/{user_id}.
// Only kind, normalized value, bounded weight, and expiry are persisted.
type Lead struct {
	ID        string    `json:"id" firestore:"id"`
	Kind      string    `json:"kind" firestore:"kind"`
	Value     string    `json:"value" firestore:"value"`
	Weight    float64   `json:"weight" firestore:"weight"`
	ExpiresAt time.Time `json:"expires_at" firestore:"expires_at"`
}

func (l Lead) MarshalJSON() ([]byte, error) {
	type alias Lead
	return json.Marshal(struct {
		alias
		ExpiresAt string `json:"expires_at"`
	}{
		alias:     alias(l),
		ExpiresAt: formatTime(l.ExpiresAt),
	})
}

// Leads is stored at users/{user_id}/config/leads.
type Leads struct {
	Leads     []Lead     `json:"leads" firestore:"leads"`
	UpdatedAt *time.Time `json:"updated_at" firestore:"updated_at,omitempty"`
}

func (l Leads) MarshalJSON() ([]byte, error) {
	leads := l.Leads
	if leads == nil {
		leads = []Lead{}
	}
	return json.Marshal(struct {
		Leads     []Lead  `json:"leads"`
		UpdatedAt *string `json:"updated_at"`
	}{
		Leads:     leads,
		UpdatedAt: formatTimePtr(l.UpdatedAt),
	})
}

// LeadVisible reports whether a lead should appear in GET /v1/leads.
// Missing or zero expires_at is treated as expired so unbounded leads cannot linger.
func LeadVisible(lead Lead, now time.Time) bool {
	if lead.ExpiresAt.IsZero() {
		return false
	}
	return lead.ExpiresAt.After(now)
}

// FilterActiveLeads returns non-expired leads, preserving input order.
func FilterActiveLeads(leads []Lead, now time.Time) []Lead {
	if len(leads) == 0 {
		return []Lead{}
	}
	out := make([]Lead, 0, len(leads))
	for _, lead := range leads {
		if LeadVisible(lead, now) {
			out = append(out, lead)
		}
	}
	return out
}

// CloneLeads copies a leads document so callers cannot mutate store state.
func CloneLeads(in Leads) Leads {
	out := Leads{}
	if in.UpdatedAt != nil {
		out.UpdatedAt = TimePtr(*in.UpdatedAt)
	}
	if in.Leads == nil {
		out.Leads = []Lead{}
		return out
	}
	out.Leads = make([]Lead, len(in.Leads))
	copy(out.Leads, in.Leads)
	return out
}
