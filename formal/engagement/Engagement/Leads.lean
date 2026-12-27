import Engagement.Decay

namespace Engagement

/-! ### Id preservation -/

theorem hardDismissLead_id (lead : Lead) :
    (hardDismissLead lead).id = lead.id :=
  rfl

theorem passiveEngageLead_id (lead : Lead) (boost : Nat) (now : Int) :
    (passiveEngageLead lead boost now).id = lead.id := by
  unfold passiveEngageLead
  cases lead.status <;> rfl

theorem hardDismissLead_status (lead : Lead) :
    (hardDismissLead lead).status = .dismissed :=
  rfl

/-! ### Lookup -/

theorem findLead_empty (leadId : String) : findLead emptyLeadWorld leadId = none :=
  rfl

theorem findLead_put_eq (w : LeadWorld) (lead : Lead) :
    findLead (putLead w lead) lead.id = some lead := by
  simp [findLead, putLead]

theorem findLead_put_ne (w : LeadWorld) (lead : Lead) (leadId : String)
    (hne : leadId ≠ lead.id) :
    findLead (putLead w lead) leadId = findLead w leadId := by
  simp [findLead, putLead, hne]

/-- Every stored lead is keyed by its own leadId. -/
def WellKeyed (w : LeadWorld) : Prop :=
  ∀ leadId lead, findLead w leadId = some lead → lead.id = leadId

theorem wellKeyed_empty : WellKeyed emptyLeadWorld := by
  intro leadId lead h
  simp [findLead, emptyLeadWorld] at h

theorem wellKeyed_put (w : LeadWorld) (lead : Lead) (hw : WellKeyed w) :
    WellKeyed (putLead w lead) := by
  intro leadId lead' h
  by_cases heq : leadId = lead.id
  · subst heq
    have : lead' = lead := by
      have := findLead_put_eq w lead
      simp [findLead] at h this
      exact Option.some.inj (h.symm.trans this)
    simp [this]
  · have hne : leadId ≠ lead.id := heq
    have h' : findLead w leadId = some lead' := by
      simpa [findLead_put_ne w lead leadId hne] using h
    exact hw leadId lead' h'

theorem wellKeyed_upsert (w : LeadWorld) (lead : Lead) (hw : WellKeyed w) :
    WellKeyed (upsertLead w lead) :=
  wellKeyed_put w _ hw

/-! ### Hard dismiss -/

theorem hardDismiss_unknown (w : LeadWorld) (leadId : String)
    (h : findLead w leadId = none) :
    hardDismiss w leadId = w := by
  simp [hardDismiss, h]

theorem findLead_hardDismiss_eq
    (w : LeadWorld) (leadId : String) (lead : Lead)
    (h : findLead w leadId = some lead) (hid : lead.id = leadId) :
    findLead (hardDismiss w leadId) leadId = some (hardDismissLead lead) := by
  simp [hardDismiss, h]
  have hkey : (hardDismissLead lead).id = leadId := by
    simp [hardDismissLead, hid]
  simpa [hkey] using findLead_put_eq w (hardDismissLead lead)

theorem wellKeyed_hardDismiss (w : LeadWorld) (leadId : String) (hw : WellKeyed w) :
    WellKeyed (hardDismiss w leadId) := by
  cases h : findLead w leadId with
  | none => simpa [hardDismiss, h] using hw
  | some lead =>
    have hid : lead.id = leadId := hw leadId lead h
    simpa [hardDismiss, h] using wellKeyed_put w (hardDismissLead lead) hw

theorem hardDismiss_marks_dismissed
    (w : LeadWorld) (leadId : String) (lead : Lead)
    (h : findLead w leadId = some lead) (hid : lead.id = leadId) :
    ∃ lead', findLead (hardDismiss w leadId) leadId = some lead' ∧
      lead'.status = .dismissed ∧ lead'.id = leadId := by
  refine ⟨hardDismissLead lead, findLead_hardDismiss_eq w leadId lead h hid, rfl, ?_⟩
  simp [hardDismissLead, hid]

/-! ### Passive engagement cannot resurrect -/

theorem passiveEngageLead_of_dismissed (lead : Lead) (boost : Nat) (now : Int)
    (h : lead.status = .dismissed) :
    passiveEngageLead lead boost now = lead := by
  simp [passiveEngageLead, h]

theorem isActive_false_of_dismissed (lead : Lead)
    (h : lead.status = .dismissed) :
    isActive lead = false := by
  simp [isActive, h]

theorem schedulable_false_of_dismissed
    (lead : Lead) (now : Int) (halfLife threshold : Nat)
    (h : lead.status = .dismissed) :
    schedulable lead now halfLife threshold = false := by
  simp [schedulable, isActive_false_of_dismissed lead h]

theorem leadSchedulable_false_of_dismissed
    (w : LeadWorld) (leadId : String) (now : Int) (halfLife threshold : Nat)
    (lead : Lead)
    (hfind : findLead w leadId = some lead)
    (hd : lead.status = .dismissed) :
    leadSchedulable w leadId now halfLife threshold = false := by
  simp [leadSchedulable, hfind, schedulable_false_of_dismissed lead now halfLife threshold hd]

theorem findLead_passive_eq
    (w : LeadWorld) (leadId : String) (lead : Lead) (boost : Nat) (now : Int)
    (h : findLead w leadId = some lead) (hid : lead.id = leadId) :
    findLead (passiveEngage w leadId boost now) leadId =
      some (passiveEngageLead lead boost now) := by
  simp [passiveEngage, h]
  have hkey : (passiveEngageLead lead boost now).id = leadId := by
    simp [passiveEngageLead_id, hid]
  simpa [hkey] using findLead_put_eq w (passiveEngageLead lead boost now)

theorem findLead_passive_ne
    (w : LeadWorld) (leadId other : String) (boost : Nat) (now : Int)
    (hw : WellKeyed w) (hne : leadId ≠ other) :
    findLead (passiveEngage w other boost now) leadId = findLead w leadId := by
  cases h : findLead w other with
  | none => simp [passiveEngage, h]
  | some lead =>
    have hid : lead.id = other := hw other lead h
    have hne' : leadId ≠ (passiveEngageLead lead boost now).id := by
      simp [passiveEngageLead_id, hid, hne]
    simp [passiveEngage, h, findLead_put_ne w (passiveEngageLead lead boost now) leadId hne']

theorem wellKeyed_passiveEngage
    (w : LeadWorld) (leadId : String) (boost : Nat) (now : Int) (hw : WellKeyed w) :
    WellKeyed (passiveEngage w leadId boost now) := by
  cases h : findLead w leadId with
  | none => simpa [passiveEngage, h] using hw
  | some lead =>
    simpa [passiveEngage, h] using wellKeyed_put w (passiveEngageLead lead boost now) hw

theorem dismissed_passive_idemp
    (w : LeadWorld) (leadId : String) (lead : Lead) (boost : Nat) (now : Int)
    (h : findLead w leadId = some lead)
    (hid : lead.id = leadId)
    (hd : lead.status = .dismissed) :
    findLead (passiveEngage w leadId boost now) leadId = some lead := by
  have hlook := findLead_passive_eq w leadId lead boost now h hid
  simpa [passiveEngageLead_of_dismissed lead boost now hd] using hlook

theorem applyPassiveEvent_preserves_dismissed
    (w : LeadWorld) (leadId : String) (lead : Lead) (ev : PassiveEvent)
    (hw : WellKeyed w)
    (h : findLead w leadId = some lead)
    (hd : lead.status = .dismissed) :
    findLead (applyPassiveEvent w ev) leadId = some lead := by
  have hid : lead.id = leadId := hw leadId lead h
  cases ev with
  | tick now =>
    simpa [applyPassiveEvent] using h
  | engage eid boost now =>
    by_cases heq : eid = leadId
    · rw [heq] at *
      exact dismissed_passive_idemp w leadId lead boost now h hid hd
    · have hne : leadId ≠ eid := fun hcontra => heq hcontra.symm
      have hkeep := findLead_passive_ne w leadId eid boost now hw hne
      simpa [applyPassiveEvent, hkeep] using h

theorem wellKeyed_applyPassiveEvent
    (w : LeadWorld) (ev : PassiveEvent) (hw : WellKeyed w) :
    WellKeyed (applyPassiveEvent w ev) := by
  cases ev with
  | tick now => simpa [applyPassiveEvent] using hw
  | engage leadId boost now =>
    simpa [applyPassiveEvent] using wellKeyed_passiveEngage w leadId boost now hw

theorem applyPassiveEvents_preserves_dismissed
    (w : LeadWorld) (leadId : String) (lead : Lead) (events : List PassiveEvent)
    (hw : WellKeyed w)
    (h : findLead w leadId = some lead)
    (hd : lead.status = .dismissed) :
    findLead (applyPassiveEvents w events) leadId = some lead := by
  induction events generalizing w with
  | nil =>
    simpa [applyPassiveEvents] using h
  | cons ev rest ih =>
    have hstep := applyPassiveEvent_preserves_dismissed w leadId lead ev hw h hd
    have hw' := wellKeyed_applyPassiveEvent w ev hw
    simpa [applyPassiveEvents] using ih (applyPassiveEvent w ev) hw' hstep

theorem wellKeyed_applyPassiveEvents
    (w : LeadWorld) (events : List PassiveEvent) (hw : WellKeyed w) :
    WellKeyed (applyPassiveEvents w events) := by
  induction events generalizing w with
  | nil => simpa [applyPassiveEvents] using hw
  | cons ev rest ih =>
    simpa [applyPassiveEvents] using
      ih (applyPassiveEvent w ev) (wellKeyed_applyPassiveEvent w ev hw)

theorem dismissed_never_scheduled_after_passive
    (w : LeadWorld) (leadId : String) (lead : Lead) (events : List PassiveEvent)
    (now : Int) (halfLife threshold : Nat)
    (hw : WellKeyed w)
    (h : findLead w leadId = some lead)
    (hd : lead.status = .dismissed) :
    leadSchedulable (applyPassiveEvents w events) leadId now halfLife threshold = false := by
  have hkeep := applyPassiveEvents_preserves_dismissed w leadId lead events hw h hd
  exact leadSchedulable_false_of_dismissed _ leadId now halfLife threshold lead hkeep hd

theorem hardDismiss_then_passive_never_scheduled
    (w : LeadWorld) (leadId : String) (lead : Lead) (events : List PassiveEvent)
    (now : Int) (halfLife threshold : Nat)
    (hw : WellKeyed w)
    (h : findLead w leadId = some lead) :
    leadSchedulable (applyPassiveEvents (hardDismiss w leadId) events) leadId
      now halfLife threshold = false := by
  have hid : lead.id = leadId := hw leadId lead h
  have hfind := hardDismiss_marks_dismissed w leadId lead h hid
  rcases hfind with ⟨lead', hlook, hd, _hid'⟩
  have hw' := wellKeyed_hardDismiss w leadId hw
  exact dismissed_never_scheduled_after_passive
    (hardDismiss w leadId) leadId lead' events now halfLife threshold hw' hlook hd

theorem hardDismiss_irreversible
    (w : LeadWorld) (leadId : String) (lead : Lead) (events : List PassiveEvent)
    (hw : WellKeyed w)
    (h : findLead w leadId = some lead) :
    ∃ lead', findLead (applyPassiveEvents (hardDismiss w leadId) events) leadId = some lead' ∧
      lead'.status = .dismissed := by
  have hid : lead.id = leadId := hw leadId lead h
  have hfind := hardDismiss_marks_dismissed w leadId lead h hid
  rcases hfind with ⟨lead', hlook, hd, _hid'⟩
  have hw' := wellKeyed_hardDismiss w leadId hw
  refine ⟨lead', ?_, hd⟩
  exact applyPassiveEvents_preserves_dismissed
    (hardDismiss w leadId) leadId lead' events hw' hlook hd

theorem dismissed_not_in_schedule
    (w : LeadWorld) (lead : Lead) (now : Int) (halfLife threshold : Nat)
    (hd : lead.status = .dismissed) :
    lead ∉ schedulableLeads w now halfLife threshold := by
  intro hmem
  have hsched : schedulable lead now halfLife threshold = true :=
    (List.mem_filter.mp hmem).2
  have hfalse := schedulable_false_of_dismissed lead now halfLife threshold hd
  simp [hfalse] at hsched

end Engagement
