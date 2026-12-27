/-
iOS `LocalPostMerge` model: backend+local merge, URL/ID dedup, chronological
sort, platform filtering, offset pagination, and the 200-post local cap.

Semantics match `ios/SiftCore/Decision/PostDecisionEngine.swift`,
`FeedFilter.swift`, `FeedPagination.swift`, and the `maxLocalPosts` prefix
used by `AppModel` / `SettingsStore`.

- Merge keeps every backend post, then appends local posts whose `id` and
  canonical URL are unseen. Locals that collide with a backend id or key,
  or with an earlier kept local, are dropped. Backend is not internally
  deduplicated.
- Sort is newest first by `publishedAt`, then `curatedAt`, then original
  relative order in the unsorted merged list.
- `appending` preserves existing order; a backend post replaces a matching
  `local-` post in place.
- Filter is `FeedFiltering.posts`: `.all` or a single platform.
- Pagination is an offset slice of the filtered list. Empty / exhausted
  pages report `hasMore = false`, matching `FeedPagination.hasMore`.
- Local cap is `Array.prefix(cap)` with default `maxLocalPosts = 200`.
  New local posts are prepended, so the prefix keeps the newest items.
-/

import LocalMerge.Canon

namespace LocalMerge

abbrev PostId := String
abbrev Url := String

inductive Platform where
  | x
  | youtube
  | rss
  | instagram
  | tiktok
  | web
  | hackernews
  | jack
  deriving DecidableEq, Repr, Inhabited

def platformRaw : Platform → String
  | .x => "x"
  | .youtube => "youtube"
  | .rss => "rss"
  | .instagram => "instagram"
  | .tiktok => "tiktok"
  | .web => "web"
  | .hackernews => "hackernews"
  | .jack => "jack"

def parsePlatform (raw : String) : Platform :=
  match raw.toLower with
  | "x" => .x
  | "youtube" => .youtube
  | "rss" => .rss
  | "instagram" => .instagram
  | "tiktok" => .tiktok
  | "hackernews" => .hackernews
  | "jack" => .jack
  | _ => .web

structure Post where
  id : PostId
  url : Url
  platform : Platform
  publishedAt : Int
  curatedAt : Int
  deriving DecidableEq, Repr, Inhabited

def canonicalKeyOf (p : Post) : String :=
  canonicalKey p.url

def localIdPrefix : String := "local-"

def isLocalId (id : PostId) : Bool :=
  id.startsWith localIdPrefix

/-- Default on-device local post cap (`DecisionEngineLimits.maxLocalPosts`). -/
def DEFAULT_LOCAL_CAP : Nat := 200

def ids (posts : List Post) : List PostId :=
  posts.map (·.id)

def keys (posts : List Post) : List String :=
  posts.map canonicalKeyOf

def UniqueIds (posts : List Post) : Prop :=
  (ids posts).Nodup

def UniqueKeys (posts : List Post) : Prop :=
  (keys posts).Nodup

def UniqueIdsAndKeys (posts : List Post) : Prop :=
  UniqueIds posts ∧ UniqueKeys posts

/-! ### Dedup / merge -/

/--
Keep the first post for each unseen `id` and canonical URL. Later collisions
are dropped. This is the local-side scan used by `LocalPostMerge.merge`.
-/
def collides (seenIDs seenKeys : List String) (p : Post) : Bool :=
  seenIDs.contains p.id || seenKeys.contains (canonicalKeyOf p)

def keepUnseen (seenIDs seenKeys : List String) : List Post → List Post
  | [] => []
  | p :: ps =>
    if collides seenIDs seenKeys p then
      keepUnseen seenIDs seenKeys ps
    else
      keepUnseen (p.id :: seenIDs) (canonicalKeyOf p :: seenKeys) ps |>.cons p

def dedup (posts : List Post) : List Post :=
  keepUnseen [] [] posts

def mergeUnsorted (backend locals : List Post) : List Post :=
  backend ++ keepUnseen (ids backend) (keys backend) locals

/-! ### Sort -/

structure Ranked where
  post : Post
  offset : Nat
  deriving DecidableEq, Repr, Inhabited

def rankedPosts (posts : List Post) : List Ranked :=
  posts.zipIdx.map fun pair => { post := pair.1, offset := pair.2 }

/-- Newest first by `publishedAt`, then `curatedAt`, then original offset. -/
def mergeBefore (a b : Ranked) : Bool :=
  decide (
    a.post.publishedAt > b.post.publishedAt ∨
    (a.post.publishedAt = b.post.publishedAt ∧ a.post.curatedAt > b.post.curatedAt) ∨
    (a.post.publishedAt = b.post.publishedAt ∧
      a.post.curatedAt = b.post.curatedAt ∧ a.offset < b.offset))

/-- Total `≤` used by `mergeSort`: `a` is not strictly after `b`. -/
def mergeLe (a b : Ranked) : Bool :=
  !mergeBefore b a

def sortRanked (posts : List Post) : List Ranked :=
  (rankedPosts posts).mergeSort mergeLe

def sortPosts (posts : List Post) : List Post :=
  (sortRanked posts).map (·.post)

/-- Chronological order on posts, ignoring the original-offset tie-breaker. -/
def chronoBefore (a b : Post) : Bool :=
  decide (
    a.publishedAt > b.publishedAt ∨
    (a.publishedAt = b.publishedAt ∧ a.curatedAt > b.curatedAt))

def chronoLe (a b : Post) : Bool :=
  decide (
    a.publishedAt > b.publishedAt ∨
    (a.publishedAt = b.publishedAt ∧ a.curatedAt ≥ b.curatedAt))

def merge (backend locals : List Post) : List Post :=
  sortPosts (mergeUnsorted backend locals)

/-! ### Appending -/

def findIndexByIdOrKey (posts : List Post) (id : PostId) (key : String) : Option Nat :=
  let rec go : Nat → List Post → Option Nat
    | _, [] => none
    | i, p :: ps =>
      if p.id == id || canonicalKeyOf p == key then some i else go (i + 1) ps
  go 0 posts

def replaceAt (posts : List Post) (idx : Nat) (post : Post) : List Post :=
  posts.zipIdx.map fun pair => if pair.2 == idx then post else pair.1

/--
`LocalPostMerge.appending`: keep existing order, skip duplicates, and replace
a matching `local-` post in place when a backend post arrives.
-/
def appending (incoming existing : List Post) : List Post :=
  incoming.foldl (fun merged post =>
    let key := canonicalKeyOf post
    match findIndexByIdOrKey merged post.id key with
    | some idx =>
      match merged[idx]? with
      | some current =>
        if isLocalId current.id && !isLocalId post.id then
          replaceAt merged idx post
        else
          merged
      | none => merged
    | none => merged ++ [post]) existing

/-! ### Filter -/

inductive FeedFilter where
  | all
  | platform (platform : Platform)
  deriving DecidableEq, Repr, Inhabited

def parseFilter (raw : String) : FeedFilter :=
  if raw.toLower == "all" || raw.isEmpty then .all
  else .platform (parsePlatform raw)

def matchesFilter (filter : FeedFilter) (p : Post) : Bool :=
  match filter with
  | .all => true
  | .platform platform => p.platform == platform

def filterPosts (posts : List Post) (filter : FeedFilter) : List Post :=
  posts.filter (matchesFilter filter)

/-! ### Pagination -/

structure Page where
  items : List Post
  nextOffset : Option Nat
  hasMore : Bool
  deriving DecidableEq, Repr, Inhabited

/--
Offset pagination of an already filtered list. `pageSize = 0` yields an empty
terminal page. `hasMore` is true exactly when a later offset remains.
-/
def paginate (posts : List Post) (offset pageSize : Nat) : Page :=
  if pageSize = 0 then
    { items := [], nextOffset := none, hasMore := false }
  else
    let rest := posts.drop offset
    let items := rest.take pageSize
    let next := offset + items.length
    if next < posts.length then
      { items := items, nextOffset := some next, hasMore := true }
    else
      { items := items, nextOffset := none, hasMore := false }

def filterPaginate (posts : List Post) (filter : FeedFilter)
    (offset pageSize : Nat) : Page :=
  paginate (filterPosts posts filter) offset pageSize

def mergedPage (backend locals : List Post) (filter : FeedFilter)
    (offset pageSize : Nat) : Page :=
  filterPaginate (merge backend locals) filter offset pageSize

/-- Drain pages until `hasMore` is false or `fuel` pages have been read. -/
def paginatePages (posts : List Post) (pageSize : Nat) :
    Nat → Nat → List (List Post)
  | 0, _ => []
  | fuel + 1, offset =>
    let page := paginate posts offset pageSize
    match page.nextOffset with
    | none => [page.items]
    | some next => page.items :: paginatePages posts pageSize fuel next

def paginateItems (posts : List Post) (pageSize offset : Nat) : List Post :=
  (paginatePages posts pageSize (posts.length + 1) offset).flatten

/-! ### Local cap -/

/-- `Array.prefix(cap)` used by `SettingsStore` and on-device refresh. -/
def capLocal (posts : List Post) (cap : Nat) : List Post :=
  posts.take cap

/-- Newest incoming locals are prepended, then the list is capped. -/
def prependAndCap (newPosts existing : List Post) (cap : Nat) : List Post :=
  capLocal (newPosts ++ existing) cap

def capLocalDefault (posts : List Post) : List Post :=
  capLocal posts DEFAULT_LOCAL_CAP

end LocalMerge
