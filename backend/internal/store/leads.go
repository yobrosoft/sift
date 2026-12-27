package store

import (
	"time"

	"github.com/yobrosoft/sift/backend/internal/model"
)

func activeLeadsDocument(doc model.Leads, now time.Time) model.Leads {
	cloned := model.CloneLeads(doc)
	cloned.Leads = model.FilterActiveLeads(cloned.Leads, now)
	return cloned
}

// leadsDocumentPath is the Firestore location for a user's synced X leads.
func leadsDocumentPath(userID string) string {
	return "users/" + userID + "/config/leads"
}

func storedLeadsDocument(leads []model.Lead, updatedAt time.Time) model.Leads {
	doc := model.Leads{
		Leads:     append([]model.Lead(nil), leads...),
		UpdatedAt: model.TimePtr(updatedAt),
	}
	if doc.Leads == nil {
		doc.Leads = []model.Lead{}
	}
	return doc
}
