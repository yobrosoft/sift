/-
Engagement-timeline core: integer lead decay, hard dismiss, budgeted fetch
slots, and pending-queue merge.

Arithmetic is exact and Mathlib-free:
- Lead weights are micro-units in `[0, W_MAX]` with `W_MAX = 1_000_000` (= 1.0).
- Time is integer nanoseconds, matching the rest of Sift.
- Default half-life is 3 days (`DEFAULT_HALF_LIFE_NS`).
- Decay is `w * 2^{-elapsed/halfLife}` evaluated with integer division and
  linear interpolation of the fractional half-life (factor `(2h - r) / 2h`).
- Fetch budgets use integer percents of cycle size `N`.
- Pending merge keys posts by canonical URL and caps the local feed.

No floating-point operations appear in this model.
-/

namespace Engagement

/-! ### Scales and defaults -/

/-- 1.0 in micro-units. -/
def W_MAX : Nat := 1_000_000

/-- Default unengaged half-life: 3 days, in nanoseconds. -/
def DEFAULT_HALF_LIFE_NS : Nat := 3 * 24 * 60 * 60 * 1_000_000_000

/-- Default prune threshold: 0.05. -/
def DEFAULT_PRUNE_THRESHOLD : Nat := 50_000

/-- Default local feed / pending-merge cap. -/
def DEFAULT_FEED_CAP : Nat := 200

/-- Default core share, in percent. -/
def DEFAULT_CORE_SHARE : Nat := 70

/-- Default inferred-lead share, in percent. -/
def DEFAULT_LEAD_SHARE : Nat := 30

/-- Default metered-lead share, in percent. -/
def DEFAULT_METERED_SHARE : Nat := 10

def clampWeight (w : Nat) : Nat :=
  min w W_MAX

def elapsedNs (now lastEngagedAt : Int) : Nat :=
  if now ≤ lastEngagedAt then 0 else (now - lastEngagedAt).toNat

/-! ### Exponential decay -/

/--
Integer exponential decay with default-style half-life.

`halfLife = 0` is treated as fully decayed. Otherwise
`k = elapsed / halfLife`, `r = elapsed % halfLife`,
`base = w / 2^k`, and the remainder scales `base` by `(2*halfLife - r) / (2*halfLife)`.
-/
def decayWeight (w elapsed halfLife : Nat) : Nat :=
  if halfLife = 0 then
    0
  else
    let k := elapsed / halfLife
    let r := elapsed % halfLife
    let base := w / 2 ^ k
    (base * (2 * halfLife - r)) / (2 * halfLife)

def decayLeadWeight (w : Nat) (now lastEngagedAt : Int) (halfLife : Nat) : Nat :=
  decayWeight (clampWeight w) (elapsedNs now lastEngagedAt) halfLife

/-- Re-engagement adds `boost` and clamps back into `[0, W_MAX]`. -/
def reengage (w boost : Nat) : Nat :=
  clampWeight (clampWeight w + boost)

def shouldPrune (w threshold : Nat) : Bool :=
  decide (w < threshold)

/-! ### Leads, hard dismiss, passive engagement -/

inductive LeadStatus where
  | active
  | dismissed
  deriving DecidableEq, Repr, Inhabited

structure Lead where
  id : String
  weight : Nat
  status : LeadStatus
  lastEngagedAt : Int
  metered : Bool
  deriving DecidableEq, Repr, Inhabited

def isDismissed (lead : Lead) : Bool :=
  lead.status == .dismissed

def isActive (lead : Lead) : Bool :=
  lead.status == .active

def hardDismissLead (lead : Lead) : Lead :=
  { lead with status := .dismissed, weight := 0 }

/--
Passive engagement never resurrects a hard-dismissed lead. Active leads may
gain bounded weight and refresh `lastEngagedAt`.
-/
def passiveEngageLead (lead : Lead) (boost : Nat) (now : Int) : Lead :=
  match lead.status with
  | .dismissed => lead
  | .active =>
    { lead with
      weight := reengage lead.weight boost
      lastEngagedAt := now }

/-- Finite lead map. `known` enumerates ids; `get` is the store. -/
structure LeadWorld where
  known : List String
  get : String → Option Lead

def emptyLeadWorld : LeadWorld :=
  { known := [], get := fun _ => none }

def findLead (w : LeadWorld) (id : String) : Option Lead :=
  w.get id

def leadKnown (w : LeadWorld) (id : String) : Bool :=
  (findLead w id).isSome

def putLead (w : LeadWorld) (lead : Lead) : LeadWorld :=
  { known := if leadKnown w lead.id then w.known else w.known ++ [lead.id]
    get := fun id => if id = lead.id then some lead else w.get id }

def upsertLead (w : LeadWorld) (lead : Lead) : LeadWorld :=
  putLead w { lead with weight := clampWeight lead.weight }

def hardDismiss (w : LeadWorld) (id : String) : LeadWorld :=
  match findLead w id with
  | none => w
  | some lead => putLead w (hardDismissLead lead)

def passiveEngage (w : LeadWorld) (id : String) (boost : Nat) (now : Int) : LeadWorld :=
  match findLead w id with
  | none => w
  | some lead => putLead w (passiveEngageLead lead boost now)

inductive PassiveEvent where
  | engage (id : String) (boost : Nat) (now : Int)
  | tick (now : Int)
  deriving DecidableEq, Repr

def applyPassiveEvent (w : LeadWorld) : PassiveEvent → LeadWorld
  | .engage id boost now => passiveEngage w id boost now
  | .tick _ => w

def applyPassiveEvents (w : LeadWorld) (events : List PassiveEvent) : LeadWorld :=
  events.foldl applyPassiveEvent w

def currentWeight (lead : Lead) (now : Int) (halfLife : Nat) : Nat :=
  decayLeadWeight lead.weight now lead.lastEngagedAt halfLife

/-- A lead is schedulable only while active and at/above the prune threshold. -/
def schedulable (lead : Lead) (now : Int) (halfLife threshold : Nat) : Bool :=
  isActive lead && decide (threshold ≤ currentWeight lead now halfLife)

def worldLeads (w : LeadWorld) : List Lead :=
  w.known.filterMap w.get

def schedulableLeads (w : LeadWorld) (now : Int) (halfLife threshold : Nat) : List Lead :=
  (worldLeads w).filter fun lead => schedulable lead now halfLife threshold

def leadSchedulable (w : LeadWorld) (id : String) (now : Int) (halfLife threshold : Nat) : Bool :=
  match findLead w id with
  | none => false
  | some lead => schedulable lead now halfLife threshold

/-! ### Budgeted slot cap -/

def pct (n share : Nat) : Nat :=
  n * share / 100

def leadCap (n leadShare : Nat) : Nat :=
  pct n leadShare

def meteredCap (n meteredShare : Nat) : Nat :=
  pct n meteredShare

/-- Reserved core floor: leftover slots after the inferred-lead cap. -/
def coreFloor (n leadShare : Nat) : Nat :=
  n - leadCap n leadShare

structure Allocation where
  core : List String
  freeLeads : List String
  meteredLeads : List String
  deriving DecidableEq, Repr, Inhabited

def Allocation.inferred (a : Allocation) : List String :=
  a.freeLeads ++ a.meteredLeads

def Allocation.scheduled (a : Allocation) : List String :=
  a.core ++ a.inferred

def Allocation.total (a : Allocation) : Nat :=
  a.scheduled.length

/--
Fill a fetch cycle of size `n`.

1. Reserve `min(coreAvailable, coreFloor)` core sources.
2. Fill inferred leads up to `leadCap`, free leads first, metered leads capped
   by `meteredCap`.
3. Give unused slots back to remaining core sources.
Inferred leads never exceed `leadCap`, so leftover capacity is not spent on
extra discovery.
-/
def allocate (n leadShare meteredShare : Nat)
    (core free metered : List String) : Allocation :=
  let lCap := leadCap n leadShare
  let mCap := meteredCap n meteredShare
  let floor := coreFloor n leadShare
  let reservedCore := core.take (min core.length floor)
  let remainingAfterReserve := n - reservedCore.length
  let leadBudget := min lCap remainingAfterReserve
  let freeTake := free.take (min free.length leadBudget)
  let leadSlotsLeft := leadBudget - freeTake.length
  let meteredTake := metered.take (min metered.length (min mCap leadSlotsLeft))
  let used := reservedCore.length + freeTake.length + meteredTake.length
  let leftover := n - used
  let extraCore := (core.drop reservedCore.length).take leftover
  { core := reservedCore ++ extraCore
    freeLeads := freeTake
    meteredLeads := meteredTake }

def allocateDefault (n : Nat) (core free metered : List String) : Allocation :=
  allocate n DEFAULT_LEAD_SHARE DEFAULT_METERED_SHARE core free metered

/-! ### Pending-queue merge -/

structure FeedItem where
  canonicalURL : String
  timestamp : Int
  pinned : Bool
  deriving DecidableEq, Repr, Inhabited

def preferItem (a b : FeedItem) : FeedItem :=
  if a.pinned && !b.pinned then a
  else if b.pinned && !a.pinned then b
  else if a.timestamp > b.timestamp then a
  else if b.timestamp > a.timestamp then b
  else if a.canonicalURL ≥ b.canonicalURL then a else b

def findItem (items : List FeedItem) (url : String) : Option FeedItem :=
  items.find? (fun item => item.canonicalURL == url)

def upsertItem (item : FeedItem) (items : List FeedItem) : List FeedItem :=
  match findItem items item.canonicalURL with
  | none => items ++ [item]
  | some existing =>
    items.map fun cur =>
      if cur.canonicalURL = item.canonicalURL then preferItem existing item else cur

def dedupItems (items : List FeedItem) : List FeedItem :=
  items.foldl (fun acc item => upsertItem item acc) []

def recencyBefore (a b : FeedItem) : Bool :=
  decide (a.timestamp > b.timestamp ∨
    (a.timestamp = b.timestamp ∧ a.canonicalURL > b.canonicalURL))

def insertByRecency (item : FeedItem) : List FeedItem → List FeedItem
  | [] => [item]
  | head :: tail =>
    if recencyBefore item head then item :: head :: tail
    else head :: insertByRecency item tail

def sortByRecency (items : List FeedItem) : List FeedItem :=
  items.foldr insertByRecency []

def pinnedItems (items : List FeedItem) : List FeedItem :=
  items.filter (fun item => item.pinned)

def unpinnedItems (items : List FeedItem) : List FeedItem :=
  items.filter (fun item => !item.pinned)

/--
Cap a recency-ordered unique feed. Pinned items are kept first; remaining
slots go to the newest unpinned items. If there are more pinned items than
`cap`, the newest pinned prefix is kept.
-/
def capFeed (cap : Nat) (items : List FeedItem) : List FeedItem :=
  let pinned := sortByRecency (pinnedItems items)
  let unpinned := sortByRecency (unpinnedItems items)
  if pinned.length ≥ cap then
    pinned.take cap
  else
    pinned ++ unpinned.take (cap - pinned.length)

/--
Merge `pending` into `visible`, keyed by canonical URL, then apply `cap`.
-/
def mergePending (visible pending : List FeedItem) (cap : Nat) : List FeedItem :=
  capFeed cap (dedupItems (visible ++ pending))

def mergePendingDefault (visible pending : List FeedItem) : List FeedItem :=
  mergePending visible pending DEFAULT_FEED_CAP

def urls (items : List FeedItem) : List String :=
  items.map (fun item => item.canonicalURL)

def uniqueURLs (items : List FeedItem) : Bool :=
  decide (urls items).Nodup

end Engagement
