import Engagement.Model

/-
Budgeted source refresh scheduler and generated-source decay/archiving.

All scores and timestamps are integers so the Swift `SourceScheduler` /
`SourceArchiver` implementations can match this model bit-for-bit.
-/

namespace Engagement

inductive SourceOrigin where
  | manual
  | generated
  deriving DecidableEq, Repr, Inhabited

structure Source where
  id : String
  enabled : Bool
  archived : Bool
  origin : SourceOrigin
  affinity : Nat
  lastFetchedAt : Option Int
  lastEngagedAt : Option Int
  lastDecayedAt : Option Int
  fetchCount : Nat
  deriving DecidableEq, Repr, Inhabited

def AFFINITY_MAX : Nat := 1_000_000
def AFFINITY_FLOOR : Nat := 0
def ARCHIVE_THRESHOLD : Nat := 50_000
def DECAY_STEP : Nat := 10_000
def DECAY_WINDOW_S : Nat := 86_400
def GRACE_S : Nat := 7 * 86_400
def DEFAULT_X_BUDGET : Nat := 100
def DEFAULT_NONX_BUDGET : Nat := 24
def AFFINITY_SHARE : Nat := 60
def STALEST_SHARE : Nat := 25
def DEFAULT_ACTIVE_CAP : Nat := 100
def DEFAULT_ARCHIVED_CAP : Nat := 1_000
def DEFAULT_TOTAL_CAP : Nat := DEFAULT_ACTIVE_CAP + DEFAULT_ARCHIVED_CAP

def clampAffinity (score : Nat) : Nat :=
  min AFFINITY_MAX (max AFFINITY_FLOOR score)

def affinitySlots (budget : Nat) : Nat :=
  budget * AFFINITY_SHARE / 100

def stalestSlots (budget : Nat) : Nat :=
  budget * STALEST_SHARE / 100

def explorationSlots (budget : Nat) : Nat :=
  budget - affinitySlots budget - stalestSlots budget

def isEligible (source : Source) : Bool :=
  source.enabled && !source.archived

def memId (id : String) : List Source → Bool
  | [] => false
  | source :: rest => source.id == id || memId id rest

def uniqueEligibleAcc (seen : List String) : List Source → List Source
  | [] => []
  | source :: rest =>
    if isEligible source && !(seen.contains source.id) then
      source :: uniqueEligibleAcc (source.id :: seen) rest
    else
      uniqueEligibleAcc seen rest

def uniqueEligible (sources : List Source) : List Source :=
  uniqueEligibleAcc [] sources

def fetchedBefore (a b : Option Int) : Bool :=
  match a, b with
  | none, none => false
  | none, some _ => true
  | some _, none => false
  | some x, some y => decide (x < y)

def affinityBefore (a b : Source) : Bool :=
  if a.affinity > b.affinity then true
  else if a.affinity < b.affinity then false
  else if fetchedBefore a.lastFetchedAt b.lastFetchedAt then true
  else if a.lastFetchedAt == b.lastFetchedAt then decide (a.id < b.id)
  else false

def stalestBefore (a b : Source) : Bool :=
  if fetchedBefore a.lastFetchedAt b.lastFetchedAt then true
  else if a.lastFetchedAt == b.lastFetchedAt then
    if a.affinity > b.affinity then true
    else if a.affinity < b.affinity then false
    else decide (a.id < b.id)
  else false

def explorationBefore (a b : Source) : Bool :=
  if a.fetchCount < b.fetchCount then true
  else if a.fetchCount > b.fetchCount then false
  else if fetchedBefore a.lastFetchedAt b.lastFetchedAt then true
  else if a.lastFetchedAt == b.lastFetchedAt then decide (a.id < b.id)
  else false

def insertBy (before : Source → Source → Bool) (source : Source) : List Source → List Source
  | [] => [source]
  | head :: tail =>
    if before source head then source :: head :: tail
    else head :: insertBy before source tail

def sortBy (before : Source → Source → Bool) (sources : List Source) : List Source :=
  sources.foldr (insertBy before) []

def takeSorted (count : Nat) (before : Source → Source → Bool) (sources : List Source) : List Source :=
  (sortBy before sources).take count

def dropIds (picked remaining : List Source) : List Source :=
  remaining.filter fun source => !(memId source.id picked)

def schedule (budget : Nat) (sources : List Source) : List Source :=
  let pool := uniqueEligible sources
  let target := min budget pool.length
  let affinity := takeSorted (affinitySlots budget) affinityBefore pool
  let afterAffinity := dropIds affinity pool
  let stalest := takeSorted (stalestSlots budget) stalestBefore afterAffinity
  let afterStalest := dropIds stalest afterAffinity
  let exploration := takeSorted (explorationSlots budget) explorationBefore afterStalest
  let afterExploration := dropIds exploration afterStalest
  let picked := affinity ++ stalest ++ exploration
  let spill := takeSorted (target - picked.length) affinityBefore afterExploration
  picked ++ spill

def scheduledIds (budget : Nat) (sources : List Source) : List String :=
  (schedule budget sources).map (fun source => source.id)

/-- Decay inactivity is engagement-only. Fetch timestamps never reset the clock. -/
def lastActivity (source : Source) : Option Int :=
  source.lastEngagedAt

def decayAnchor (source : Source) : Option Int :=
  match source.lastDecayedAt, source.lastEngagedAt with
  | some decayed, _ => some decayed
  | none, engaged => engaged

def elapsedSeconds (now : Int) (activity : Option Int) : Nat :=
  match activity with
  | none => 0
  | some ts => if now ≤ ts then 0 else (now - ts).toNat

def decayAffinity (score elapsed window step floor : Nat) : Nat :=
  if window = 0 ∨ elapsed = 0 ∨ step = 0 then
    max (clampAffinity floor) (clampAffinity score)
  else if elapsed / window = 0 then
    max (clampAffinity floor) (clampAffinity score)
  else
    max (clampAffinity floor)
      (if (elapsed / window) * step ≥ clampAffinity score then 0
       else clampAffinity score - (elapsed / window) * step)

def decayAffinityDefault (score elapsed : Nat) : Nat :=
  decayAffinity score elapsed DECAY_WINDOW_S DECAY_STEP AFFINITY_FLOOR

def shouldArchiveGenerated (source : Source) (decayed elapsed : Nat) : Bool :=
  source.origin == .generated &&
    !source.archived &&
    decide (elapsed ≥ GRACE_S) &&
    decide (decayed < ARCHIVE_THRESHOLD)

def decayWindows (now : Int) (source : Source) : Nat :=
  match decayAnchor source with
  | none => 0
  | some anchor => elapsedSeconds now (some anchor) / DECAY_WINDOW_S

def advancedDecayAt (now : Int) (source : Source) : Option Int :=
  match decayAnchor source with
  | none => some now
  | some anchor =>
    some (anchor + Int.ofNat (decayWindows now source * DECAY_WINDOW_S))

def decaySource (now : Int) (source : Source) : Source :=
  if source.origin != .generated ∨ source.archived then
    { source with affinity := clampAffinity source.affinity }
  else
    match source.lastEngagedAt with
    | none =>
      { source with
        affinity := clampAffinity source.affinity
        lastEngagedAt := some now
        lastDecayedAt := some now }
    | some _ =>
      { source with
        affinity :=
          if decayWindows now source = 0 then
            clampAffinity source.affinity
          else
            decayAffinityDefault (clampAffinity source.affinity)
              (decayWindows now source * DECAY_WINDOW_S)
        lastDecayedAt := advancedDecayAt now source }

def archiveSource (now : Int) (source : Source) : Source :=
  if source.origin != .generated then
    { source with archived := false }
  else if shouldArchiveGenerated source source.affinity (elapsedSeconds now (lastActivity source)) then
    { source with archived := true, enabled := false }
  else
    source

def archiveRankBefore (a b : Source) : Bool :=
  if a.affinity < b.affinity then true
  else if a.affinity > b.affinity then false
  else
    match a.lastFetchedAt, b.lastFetchedAt with
    | none, none => decide (a.id < b.id)
    | none, some _ => false
    | some _, none => true
    | some x, some y =>
      if x < y then true
      else if x > y then false
      else decide (a.id < b.id)

def activeSources (sources : List Source) : List Source :=
  sources.filter fun source => !source.archived

def generatedActive (sources : List Source) : List Source :=
  sources.filter fun source => !source.archived && source.origin == .generated

def archiveIds (ids : List String) (sources : List Source) : List Source :=
  sources.map fun source =>
    if ids.contains source.id && source.origin == .generated then
      { source with archived := true, enabled := false }
    else
      source

def enforceActiveCap (cap : Nat) (sources : List Source) : List Source :=
  if (activeSources sources).length ≤ cap then
    sources
  else
    archiveIds
      (((sortBy archiveRankBefore (generatedActive sources)).take
          ((activeSources sources).length - cap)).map (fun source => source.id))
      sources

def maintain (now : Int) (cap : Nat) (sources : List Source) : List Source :=
  let decayed := sources.map (decaySource now)
  let archived := decayed.map (archiveSource now)
  enforceActiveCap cap archived

def sourceIds (sources : List Source) : List String :=
  sources.map (fun source => source.id)

def nodupIds (sources : List Source) : Bool :=
  decide (sourceIds sources).Nodup

end Engagement
