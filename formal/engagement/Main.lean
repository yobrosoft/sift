import Lean.Data.Json
import Engagement.Model
import Engagement.Scheduler

open Lean
open Engagement

structure OracleState where
  leads : LeadWorld := emptyLeadWorld

def jsonInt (j : Json) (key : String) : Except String Int := do
  let v ← j.getObjVal? key
  v.getInt?

def jsonNat (j : Json) (key : String) : Except String Nat := do
  let v ← j.getObjVal? key
  v.getNat?

def jsonStr (j : Json) (key : String) : Except String String := do
  let v ← j.getObjVal? key
  v.getStr?

def jsonBool (j : Json) (key : String) : Except String Bool := do
  let v ← j.getObjVal? key
  v.getBool?

def optNat (j : Json) (key : String) (fallback : Nat) : Nat :=
  match j.getObjVal? key with
  | .error _ => fallback
  | .ok v =>
    match v.getNat? with
    | .ok n => n
    | .error _ => fallback

def optInt (j : Json) (key : String) (fallback : Int) : Int :=
  match j.getObjVal? key with
  | .error _ => fallback
  | .ok v =>
    match v.getInt? with
    | .ok n => n
    | .error _ => fallback

def okObj (fields : List (String × Json)) : Json :=
  Json.mkObj (("ok", Json.bool true) :: fields)

def errObj (msg : String) : Json :=
  Json.mkObj [("ok", Json.bool false), ("error", Json.str msg)]

def statusJson : LeadStatus → Json
  | .active => Json.str "active"
  | .dismissed => Json.str "dismissed"

def leadJson (lead : Lead) (now : Int) (halfLife threshold : Nat) : Json :=
  Json.mkObj [
    ("id", Json.str lead.id),
    ("weight", toJson lead.weight),
    ("status", statusJson lead.status),
    ("last_engaged_at_ns", toJson lead.lastEngagedAt),
    ("metered", Json.bool lead.metered),
    ("current_weight", toJson (currentWeight lead now halfLife)),
    ("schedulable", Json.bool (schedulable lead now halfLife threshold)),
    ("dismissed", Json.bool (isDismissed lead))
  ]

def itemJson (item : FeedItem) : Json :=
  Json.mkObj [
    ("canonical_url", Json.str item.canonicalURL),
    ("timestamp_ns", toJson item.timestamp),
    ("pinned", Json.bool item.pinned)
  ]

def parseStatus (s : String) : Except String LeadStatus :=
  match s with
  | "active" => .ok .active
  | "dismissed" => .ok .dismissed
  | other => .error s!"unknown lead status: {other}"

def parseLead (j : Json) : Except String Lead := do
  let id ← jsonStr j "id"
  let weight := optNat j "weight" W_MAX
  let status ←
    match j.getObjVal? "status" with
    | .error _ => .ok LeadStatus.active
    | .ok v =>
      match v.getStr? with
      | .ok s => parseStatus s
      | .error e => .error e
  let last := optInt j "last_engaged_at_ns" 0
  let metered :=
    match j.getObjVal? "metered" with
    | .ok v => v.getBool?.toOption.getD false
    | .error _ => false
  pure { id := id, weight := clampWeight weight, status := status, lastEngagedAt := last, metered := metered }

def parseItem (j : Json) : Except String FeedItem := do
  let url ← jsonStr j "canonical_url"
  let ts ← jsonInt j "timestamp_ns"
  let pinned :=
    match j.getObjVal? "pinned" with
    | .ok v => v.getBool?.toOption.getD false
    | .error _ => false
  pure { canonicalURL := url, timestamp := ts, pinned := pinned }

def parseItems (j : Json) (key : String) : Except String (List FeedItem) := do
  let arr ← (← j.getObjVal? key).getArr?
  arr.toList.mapM parseItem

def parseStrList (j : Json) (key : String) : Except String (List String) := do
  let arr ← (← j.getObjVal? key).getArr?
  arr.toList.mapM fun v => v.getStr?

def optBool (j : Json) (key : String) (fallback : Bool) : Bool :=
  match j.getObjVal? key with
  | .ok v => v.getBool?.toOption.getD fallback
  | .error _ => fallback

def optOrigin (j : Json) : SourceOrigin :=
  match j.getObjVal? "origin" with
  | .ok v =>
    match v.getStr? with
    | .ok "generated" => .generated
    | _ => .manual
  | .error _ => .manual

def optTimestamp (j : Json) (key : String) : Option Int :=
  match j.getObjVal? key with
  | .error _ => none
  | .ok v =>
    match v.getInt? with
    | .ok n => some n
    | .error _ => none

def parseSource (j : Json) : Except String Source := do
  let id ← jsonStr j "id"
  pure {
    id := id
    enabled := optBool j "enabled" true
    archived := optBool j "archived" false
    origin := optOrigin j
    affinity := clampAffinity (optNat j "affinity" 0)
    lastFetchedAt := optTimestamp j "last_fetched_at"
    lastEngagedAt := optTimestamp j "last_engaged_at"
    lastDecayedAt := optTimestamp j "last_decayed_at"
    fetchCount := optNat j "fetch_count" 0
  }

def parseSources (j : Json) : Except String (List Source) := do
  let arr ← (← j.getObjVal? "sources").getArr?
  arr.toList.mapM parseSource

def originJson : SourceOrigin → Json
  | .manual => Json.str "manual"
  | .generated => Json.str "generated"

def timestampJson : Option Int → Json
  | none => Json.null
  | some n => toJson n

def sourceJson (source : Source) : Json :=
  Json.mkObj [
    ("id", Json.str source.id),
    ("enabled", Json.bool source.enabled),
    ("archived", Json.bool source.archived),
    ("origin", originJson source.origin),
    ("affinity", toJson source.affinity),
    ("last_fetched_at", timestampJson source.lastFetchedAt),
    ("last_engaged_at", timestampJson source.lastEngagedAt),
    ("last_decayed_at", timestampJson source.lastDecayedAt),
    ("fetch_count", toJson source.fetchCount)
  ]

def parsePassiveEvent (j : Json) : Except String PassiveEvent := do
  let kind ← jsonStr j "kind"
  match kind with
  | "tick" =>
    let now ← jsonInt j "now_ns"
    pure (.tick now)
  | "engage" =>
    let id ← jsonStr j "id"
    let boost := optNat j "boost" 0
    let now ← jsonInt j "now_ns"
    pure (.engage id boost now)
  | other =>
    .error s!"unknown passive event kind: {other}"

def parsePassiveEvents (j : Json) : Except String (List PassiveEvent) := do
  let arr ← (← j.getObjVal? "events").getArr?
  arr.toList.mapM parsePassiveEvent

def snapshotLead (w : LeadWorld) (id : String) (now : Int) (halfLife threshold : Nat) :
    List (String × Json) :=
  match findLead w id with
  | none =>
    [ ("found", Json.bool false),
      ("schedulable", Json.bool false),
      ("dismissed", Json.bool false) ]
  | some lead =>
    [ ("found", Json.bool true),
      ("lead", leadJson lead now halfLife threshold) ]

def handle (st : OracleState) (j : Json) : OracleState × Json :=
  match jsonStr j "op" with
  | .error e => (st, errObj e)
  | .ok op =>
    match op with
    | "reset" =>
      ({ leads := emptyLeadWorld }, okObj [])
    | "decay" =>
      match jsonNat j "weight", jsonNat j "elapsed_ns" with
      | .ok weight, .ok elapsed =>
        let halfLife := optNat j "half_life_ns" DEFAULT_HALF_LIFE_NS
        let threshold := optNat j "prune_threshold" DEFAULT_PRUNE_THRESHOLD
        let decayed := decayWeight (clampWeight weight) elapsed halfLife
        (st, okObj [
          ("weight", toJson decayed),
          ("pruned", Json.bool (shouldPrune decayed threshold)),
          ("half_life_ns", toJson halfLife)
        ])
      | _, _ =>
        (st, errObj "decay requires weight, elapsed_ns")
    | "reengage" =>
      match jsonNat j "weight", jsonNat j "boost" with
      | .ok weight, .ok boost =>
        let next := reengage weight boost
        (st, okObj [
          ("weight", toJson next),
          ("increased", Json.bool (decide (clampWeight weight < next) || decide (boost = 0 ∧ clampWeight weight = next)))
        ])
      | _, _ =>
        (st, errObj "reengage requires weight, boost")
    | "upsert_lead" =>
      match parseLead j with
      | .ok lead =>
        let leads' := upsertLead st.leads lead
        ({ leads := leads' }, okObj (snapshotLead leads' lead.id lead.lastEngagedAt DEFAULT_HALF_LIFE_NS DEFAULT_PRUNE_THRESHOLD))
      | .error e =>
        (st, errObj e)
    | "decay_lead" =>
      match jsonStr j "id", jsonInt j "now_ns" with
      | .ok id, .ok now =>
        let halfLife := optNat j "half_life_ns" DEFAULT_HALF_LIFE_NS
        (st, okObj (snapshotLead st.leads id now halfLife (optNat j "prune_threshold" DEFAULT_PRUNE_THRESHOLD)))
      | _, _ =>
        (st, errObj "decay_lead requires id, now_ns")
    | "hard_dismiss" =>
      match jsonStr j "id" with
      | .ok id =>
        let leads' := hardDismiss st.leads id
        let now := optInt j "now_ns" 0
        ({ leads := leads' }, okObj (snapshotLead leads' id now DEFAULT_HALF_LIFE_NS DEFAULT_PRUNE_THRESHOLD))
      | .error e =>
        (st, errObj e)
    | "passive_engage" =>
      match jsonStr j "id", jsonInt j "now_ns" with
      | .ok id, .ok now =>
        let boost := optNat j "boost" 0
        let leads' := passiveEngage st.leads id boost now
        ({ leads := leads' }, okObj (snapshotLead leads' id now DEFAULT_HALF_LIFE_NS DEFAULT_PRUNE_THRESHOLD))
      | _, _ =>
        (st, errObj "passive_engage requires id, now_ns")
    | "apply_passive" =>
      match parsePassiveEvents j with
      | .ok events =>
        let leads' := applyPassiveEvents st.leads events
        ({ leads := leads' }, okObj [
          ("leads", Json.arr ((worldLeads leads').map fun lead =>
            leadJson lead (optInt j "now_ns" 0) DEFAULT_HALF_LIFE_NS DEFAULT_PRUNE_THRESHOLD).toArray)
        ])
      | .error e =>
        (st, errObj e)
    | "snapshot_lead" =>
      match jsonStr j "id" with
      | .ok id =>
        let now := optInt j "now_ns" 0
        let halfLife := optNat j "half_life_ns" DEFAULT_HALF_LIFE_NS
        let threshold := optNat j "prune_threshold" DEFAULT_PRUNE_THRESHOLD
        (st, okObj (snapshotLead st.leads id now halfLife threshold))
      | .error e =>
        (st, errObj e)
    | "schedule" =>
      let now := optInt j "now_ns" 0
      let halfLife := optNat j "half_life_ns" DEFAULT_HALF_LIFE_NS
      let threshold := optNat j "prune_threshold" DEFAULT_PRUNE_THRESHOLD
      let n := optNat j "n" 10
      let live := schedulableLeads st.leads now halfLife threshold
      let free := (live.filter (fun lead => !lead.metered)).map (fun lead => lead.id)
      let metered := (live.filter (fun lead => lead.metered)).map (fun lead => lead.id)
      let core :=
        match parseStrList j "core" with
        | .ok ids => ids
        | .error _ => []
      let alloc := allocateDefault n core free metered
      (st, okObj [
        ("core", Json.arr (alloc.core.map Json.str).toArray),
        ("free_leads", Json.arr (alloc.freeLeads.map Json.str).toArray),
        ("metered_leads", Json.arr (alloc.meteredLeads.map Json.str).toArray),
        ("inferred", Json.arr (alloc.inferred.map Json.str).toArray),
        ("scheduled", Json.arr (alloc.scheduled.map Json.str).toArray),
        ("total", toJson alloc.total),
        ("lead_cap", toJson (leadCap n DEFAULT_LEAD_SHARE)),
        ("metered_cap", toJson (meteredCap n DEFAULT_METERED_SHARE)),
        ("core_floor", toJson (coreFloor n DEFAULT_LEAD_SHARE))
      ])
    | "allocate" =>
      match jsonNat j "n", parseStrList j "core", parseStrList j "free_leads", parseStrList j "metered_leads" with
      | .ok n, .ok core, .ok free, .ok metered =>
        let leadShare := optNat j "lead_share" DEFAULT_LEAD_SHARE
        let meteredShare := optNat j "metered_share" DEFAULT_METERED_SHARE
        let alloc := allocate n leadShare meteredShare core free metered
        (st, okObj [
          ("core", Json.arr (alloc.core.map Json.str).toArray),
          ("free_leads", Json.arr (alloc.freeLeads.map Json.str).toArray),
          ("metered_leads", Json.arr (alloc.meteredLeads.map Json.str).toArray),
          ("inferred", Json.arr (alloc.inferred.map Json.str).toArray),
          ("scheduled", Json.arr (alloc.scheduled.map Json.str).toArray),
          ("total", toJson alloc.total),
          ("lead_cap", toJson (leadCap n leadShare)),
          ("metered_cap", toJson (meteredCap n meteredShare)),
          ("core_floor", toJson (coreFloor n leadShare))
        ])
      | _, _, _, _ =>
        (st, errObj "allocate requires n, core, free_leads, metered_leads")
    | "merge_pending" =>
      match parseItems j "visible", parseItems j "pending" with
      | .ok visible, .ok pending =>
        let cap := optNat j "cap" DEFAULT_FEED_CAP
        let merged := mergePending visible pending cap
        (st, okObj [
          ("items", Json.arr (merged.map itemJson).toArray),
          ("length", toJson merged.length),
          ("cap", toJson cap),
          ("unique", Json.bool (uniqueURLs merged))
        ])
      | _, _ =>
        (st, errObj "merge_pending requires visible and pending arrays")
    | "source_slots" =>
      let budget := optNat j "budget" DEFAULT_NONX_BUDGET
      (st, okObj [
        ("affinity", toJson (affinitySlots budget)),
        ("stalest", toJson (stalestSlots budget)),
        ("exploration", toJson (explorationSlots budget)),
        ("budget", toJson budget)
      ])
    | "schedule_sources" =>
      match parseSources j with
      | .ok sources =>
        let budget := optNat j "budget" DEFAULT_NONX_BUDGET
        let scheduled := schedule budget sources
        let eligible := uniqueEligible sources
        (st, okObj [
          ("scheduled", Json.arr (scheduled.map (fun source => Json.str source.id)).toArray),
          ("length", toJson scheduled.length),
          ("budget", toJson budget),
          ("eligible", toJson eligible.length),
          ("unique", Json.bool (nodupIds scheduled))
        ])
      | .error e =>
        (st, errObj e)
    | "decay_source_affinity" =>
      match jsonNat j "affinity", jsonNat j "elapsed_s" with
      | .ok affinity, .ok elapsed =>
        let decayed := decayAffinityDefault affinity elapsed
        (st, okObj [
          ("affinity", toJson decayed),
          ("floor", toJson AFFINITY_FLOOR),
          ("max", toJson AFFINITY_MAX)
        ])
      | _, _ =>
        (st, errObj "decay_source_affinity requires affinity, elapsed_s")
    | "maintain_sources" =>
      match parseSources j, jsonInt j "now" with
      | .ok sources, .ok now =>
        let cap := optNat j "active_cap" DEFAULT_ACTIVE_CAP
        let maintained := maintain now cap sources
        (st, okObj [
          ("sources", Json.arr (maintained.map sourceJson).toArray),
          ("length", toJson maintained.length),
          ("active_cap", toJson cap),
          ("manual_archived", Json.bool (maintained.any fun source =>
            source.origin == .manual && source.archived))
        ])
      | _, _ =>
        (st, errObj "maintain_sources requires sources, now")
    | other =>
      (st, errObj s!"unknown op: {other}")

partial def loop (stdin stdout : IO.FS.Stream) (st : OracleState) : IO Unit := do
  let line ← stdin.getLine
  if line.isEmpty then
    pure ()
  else
    let trimmed := line.trimAscii.toString
    if trimmed.isEmpty then
      loop stdin stdout st
    else
      match Json.parse trimmed with
      | .error e =>
        stdout.putStrLn (errObj e).compress
        stdout.flush
        loop stdin stdout st
      | .ok j =>
        let (st', out) := handle st j
        stdout.putStrLn out.compress
        stdout.flush
        loop stdin stdout st'

def main : IO Unit := do
  let stdin ← IO.getStdin
  let stdout ← IO.getStdout
  loop stdin stdout {}
