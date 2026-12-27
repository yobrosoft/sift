/-
Feed TTL ingestion, expiry filtering, and bounded cursor pagination.

Semantics match the Go backend:
- API `normalizePost` expiry: `max(curatedAt, now).Add(postTTL)`
- Store `postVisible` / `collectVisibleFeedPage` / `ListPosts`
- Canonical order: `curated_at DESC`, then `id DESC`
- `maxFeedScanBatches = 10`

Timestamps and durations are integer nanoseconds, matching Go `time.Time` /
`time.Duration` arithmetic. Legacy unset expiry is `none`; Go zero time is
`some 0`. Both stay visible.
-/

namespace Feed

abbrev UserId := String
abbrev PostId := String

/-- `none` is unset; `some 0` is Go's zero `expires_at`. -/
abbrev ExpiresAt := Option Int

structure Post where
  id : PostId
  curatedAt : Int
  expiresAt : ExpiresAt
  deriving DecidableEq, Repr, Inhabited

structure Cursor where
  curatedAt : Int
  id : PostId
  deriving DecidableEq, Repr, Inhabited

structure Page where
  items : List Post
  next : Option Cursor
  deriving DecidableEq, Repr, Inhabited

structure World where
  posts : UserId → List Post

def emptyWorld : World := { posts := fun _ => [] }

def lookup (w : World) (user : UserId) : List Post :=
  w.posts user

def replaceUser (w : World) (user : UserId) (posts : List Post) : World :=
  { posts := fun other => if other = user then posts else w.posts other }

def maxFeedScanBatches : Nat := 10

def maxInt (a b : Int) : Int :=
  if a ≥ b then a else b

/-- API ingest: `expires_at = max(curated_at, now) + ttl`. -/
def computeExpiresAt (curatedAt now ttl : Int) : Int :=
  maxInt curatedAt now + ttl

def isLegacyExpires : ExpiresAt → Bool
  | none => true
  | some e => e == 0

/--
Store `postVisible` inverted: a post is expired when `expires_at` is set,
non-zero, and `expires_at <= now`. Boundary `expires_at == now` is expired.
-/
def isExpired (now : Int) : ExpiresAt → Bool
  | none => false
  | some e =>
    if e == 0 then false else decide (e ≤ now)

def postVisible (now : Int) (p : Post) : Bool :=
  !isExpired now p.expiresAt

def ingestPost (id : PostId) (curatedAt now ttl : Int) : Post :=
  { id := id, curatedAt := curatedAt, expiresAt := some (computeExpiresAt curatedAt now ttl) }

/-- Canonical feed order: `curated_at DESC`, then `id DESC`. -/
def feedBefore (a b : Post) : Bool :=
  decide (a.curatedAt > b.curatedAt ∨ (a.curatedAt = b.curatedAt ∧ a.id > b.id))

/-- Total `≤` used by `mergeSort`: `a` is not strictly after `b`. -/
def feedLe (a b : Post) : Bool :=
  !feedBefore b a

def afterCursorPost (p : Post) (c : Cursor) : Bool :=
  decide (p.curatedAt < c.curatedAt ∨ (p.curatedAt = c.curatedAt ∧ p.id < c.id))

def afterCursor (a b : Cursor) : Bool :=
  decide (a.curatedAt < b.curatedAt ∨ (a.curatedAt = b.curatedAt ∧ a.id < b.id))

def postCursor (p : Post) : Cursor :=
  { curatedAt := p.curatedAt, id := p.id }

def orderedPosts (posts : List Post) : List Post :=
  posts.mergeSort feedLe

def remainingAfter (ordered : List Post) (cursor : Option Cursor) : List Post :=
  match cursor with
  | none => ordered
  | some c => ordered.dropWhile (fun p => !afterCursorPost p c)

def fetchBatch (ordered : List Post) (cursor : Option Cursor) (n : Nat) : List Post :=
  (remainingAfter ordered cursor).take n

def upsertOne (posts : List Post) (p : Post) : List Post :=
  p :: posts.filter (fun q => q.id != p.id)

def upsert (w : World) (user : UserId) (p : Post) : World :=
  replaceUser w user (upsertOne (lookup w user) p)

def upsertPosts (w : World) (user : UserId) (posts : List Post) : World :=
  posts.foldl (fun acc p => upsert acc user p) w

def ingest (w : World) (user : UserId) (id : PostId) (curatedAt now ttl : Int) : World :=
  upsert w user (ingestPost id curatedAt now ttl)

/--
Walk one fetched batch, appending visible posts until `need` items are
collected. The boolean is `true` when the `need` cap is hit, matching Go's
early return once `limit+1` visible posts are found.
-/
def collectFromBatch (now : Int) (need : Nat) (acc : List Post) :
    List Post → List Post × Bool
  | [] => (acc, false)
  | p :: ps =>
    if postVisible now p then
      let acc' := acc ++ [p]
      if acc'.length ≥ need then
        (acc', true)
      else
        collectFromBatch now need acc' ps
    else
      collectFromBatch now need acc ps

def feedPage (visible : List Post) (limit : Nat) : Page :=
  if visible.length > limit then
    let items := visible.take limit
    match items.getLast? with
    | some last => { items := items, next := some (postCursor last) }
    | none => { items := items, next := none }
  else
    { items := visible, next := none }

structure ScanState where
  cursor : Option Cursor
  visible : List Post
  lastScanned : Option Cursor
  lastBatchFull : Bool
  deriving Repr

def scanCappedPage (st : ScanState) : Page :=
  if st.lastBatchFull then
    match st.lastScanned with
    | some c => { items := st.visible, next := some c }
    | none => { items := st.visible, next := none }
  else
    { items := st.visible, next := none }

/--
Bounded scan matching `collectVisibleFeedPage`. `fuel` starts at
`maxFeedScanBatches`.
-/
def collectLoop (limit : Nat) (now : Int) (ordered : List Post) (fuel : Nat)
    (st : ScanState) : Page :=
  match fuel with
  | 0 => scanCappedPage st
  | fuel' + 1 =>
    let batchSize := limit + 1
    let batch := fetchBatch ordered st.cursor batchSize
    let collected := collectFromBatch now batchSize st.visible batch
    if collected.2 then
      feedPage collected.1 limit
    else
      match batch.getLast? with
      | none =>
        { items := collected.1, next := none }
      | some lastPost =>
        let last := postCursor lastPost
        let lastFull := batch.length == batchSize
        if lastFull then
          collectLoop limit now ordered fuel'
            { cursor := some last
              visible := collected.1
              lastScanned := some last
              lastBatchFull := true }
        else
          { items := collected.1, next := none }

def collectVisibleFeedPage (limit : Nat) (now : Int) (ordered : List Post)
    (cursor : Option Cursor) : Page :=
  if limit = 0 then
    { items := [], next := none }
  else
    collectLoop limit now ordered maxFeedScanBatches
      { cursor := cursor
        visible := []
        lastScanned := none
        lastBatchFull := false }

def listFeed (w : World) (user : UserId) (now : Int) (limit : Nat)
    (cursor : Option Cursor) : Page :=
  collectVisibleFeedPage limit now (orderedPosts (lookup w user)) cursor

def livePosts (posts : List Post) (now : Int) (cursor : Option Cursor) : List Post :=
  (remainingAfter (orderedPosts posts) cursor).filter (fun p => postVisible now p)

/--
Drain pages until `next` is empty or `fuel` pages have been read. Each
non-terminal page consumes at least one remaining ordered row, so
`posts.length + 1` fuel is enough to finish.
-/
def paginatePages (w : World) (user : UserId) (now : Int) (limit : Nat) :
    Nat → Option Cursor → List (List Post)
  | 0, _ => []
  | fuel + 1, cursor =>
    let page := listFeed w user now limit cursor
    match page.next with
    | none => [page.items]
    | some c => page.items :: paginatePages w user now limit fuel (some c)

def paginateItems (w : World) (user : UserId) (now : Int) (limit : Nat)
    (cursor : Option Cursor) : List Post :=
  (paginatePages w user now limit ((lookup w user).length + 1) cursor).flatten

def pageIds (items : List Post) : List PostId :=
  items.map (·.id)

end Feed
