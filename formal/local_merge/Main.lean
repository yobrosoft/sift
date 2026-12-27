import Lean.Data.Json
import LocalMerge.Model

open Lean
open LocalMerge

def jsonInt (j : Json) (key : String) : Except String Int := do
  let v ← j.getObjVal? key
  v.getInt?

def jsonNat (j : Json) (key : String) : Except String Nat := do
  let v ← j.getObjVal? key
  v.getNat?

def jsonStr (j : Json) (key : String) : Except String String := do
  let v ← j.getObjVal? key
  v.getStr?

def optNat (j : Json) (key : String) (fallback : Nat) : Nat :=
  match j.getObjVal? key with
  | .error _ => fallback
  | .ok v =>
    match v.getNat? with
    | .ok n => n
    | .error _ => fallback

def optStr (j : Json) (key : String) (fallback : String) : String :=
  match j.getObjVal? key with
  | .error _ => fallback
  | .ok v =>
    match v.getStr? with
    | .ok s => s
    | .error _ => fallback

def okObj (fields : List (String × Json)) : Json :=
  Json.mkObj (("ok", Json.bool true) :: fields)

def errObj (msg : String) : Json :=
  Json.mkObj [("ok", Json.bool false), ("error", Json.str msg)]

def optNatJson : Option Nat → Json
  | none => Json.null
  | some n => toJson n

def optStrJson : Option String → Json
  | none => Json.null
  | some s => Json.str s

def parseOptStr (j : Json) (key : String) : Option String :=
  match j.getObjVal? key with
  | .error _ => none
  | .ok v =>
    if v.isNull then none
    else v.getStr?.toOption

def postJson (p : Post) : Json :=
  Json.mkObj [
    ("id", Json.str p.id),
    ("url", Json.str p.url),
    ("canonical_key", Json.str (canonicalKeyOf p)),
    ("platform", Json.str (platformRaw p.platform)),
    ("published_at_ns", toJson p.publishedAt),
    ("curated_at_ns", toJson p.curatedAt)
  ]

def postsJson (posts : List Post) : Json :=
  Json.arr (posts.map postJson).toArray

def parsePost (j : Json) : Except String Post := do
  let id ← jsonStr j "id"
  let url ← jsonStr j "url"
  let platform := parsePlatform (optStr j "platform" "web")
  let published ← jsonInt j "published_at_ns"
  let curated ← jsonInt j "curated_at_ns"
  pure { id := id, url := url, platform := platform, publishedAt := published, curatedAt := curated }

def parsePosts (j : Json) (key : String) : Except String (List Post) := do
  let arr ← (← j.getObjVal? key).getArr?
  arr.toList.mapM parsePost

def parseBackendPage (j : Json) : Except String BackendPage := do
  let posts ← parsePosts j "posts"
  pure { posts := posts, nextCursor := parseOptStr j "next_cursor" }

def parseBackendPages (j : Json) : Except String (List BackendPage) := do
  let arr ← (← j.getObjVal? "pages").getArr?
  arr.toList.mapM parseBackendPage

def loadedFeedJson (feed : LoadedFeed) : List (String × Json) :=
  [ ("posts", postsJson feed.posts),
    ("visible", postsJson (visiblePosts feed)),
    ("next_cursor", optStrJson feed.nextCursor),
    ("has_more", Json.bool (feedHasMore feed.nextCursor)),
    ("paging_paused", Json.bool feed.pagingPaused),
    ("visible_count", toJson (visiblePosts feed).length) ]

def parseFilterField (j : Json) : FeedFilter :=
  parseFilter (optStr j "filter" "all")

def uniqueFlags (posts : List Post) : List (String × Json) :=
  [ ("unique_ids", Json.bool (decide (ids posts).Nodup)),
    ("unique_keys", Json.bool (decide (keys posts).Nodup)),
    ("length", toJson posts.length) ]

def pageFields (page : Page) : List (String × Json) :=
  [ ("items", postsJson page.items),
    ("next_offset", optNatJson page.nextOffset),
    ("has_more", Json.bool page.hasMore),
    ("length", toJson page.items.length) ]

def handle (j : Json) : Json :=
  match jsonStr j "op" with
  | .error e => errObj e
  | .ok op =>
    match op with
    | "reset" =>
      okObj []
    | "canonical_key" =>
      match jsonStr j "url" with
      | .ok url =>
        okObj [
          ("canonical_key", Json.str (canonicalKey url)),
          ("canonicalized", Json.bool (canonicalize url).isSome)
        ]
      | .error e => errObj e
    | "merge" =>
      match parsePosts j "backend", parsePosts j "local" with
      | .ok backend, .ok locals =>
        let merged := merge backend locals
        okObj (("posts", postsJson merged) :: uniqueFlags merged)
      | _, _ =>
        errObj "merge requires backend and local arrays"
    | "appending" =>
      match parsePosts j "existing", parsePosts j "incoming" with
      | .ok existing, .ok incoming =>
        let appended := appending incoming existing
        okObj (("posts", postsJson appended) :: uniqueFlags appended)
      | _, _ =>
        errObj "appending requires existing and incoming arrays"
    | "dedup" =>
      match parsePosts j "posts" with
      | .ok posts =>
        let deduped := dedup posts
        okObj (("posts", postsJson deduped) :: uniqueFlags deduped)
      | .error e => errObj e
    | "sort" =>
      match parsePosts j "posts" with
      | .ok posts =>
        let sorted := sortPosts posts
        okObj (("posts", postsJson sorted) :: uniqueFlags sorted)
      | .error e => errObj e
    | "filter" =>
      match parsePosts j "posts" with
      | .ok posts =>
        let filtered := filterPosts posts (parseFilterField j)
        okObj (("posts", postsJson filtered) :: uniqueFlags filtered)
      | .error e => errObj e
    | "normalize_cursor" =>
      let cursor := parseOptStr j "cursor"
      okObj [
        ("cursor", optStrJson (normalizedCursor cursor)),
        ("has_more", Json.bool (feedHasMore cursor))
      ]
    | "visible_posts" =>
      match parsePosts j "posts" with
      | .ok posts =>
        let feed : LoadedFeed :=
          { posts := posts
            nextCursor := parseOptStr j "next_cursor"
            filter := parseFilterField j
            pagingPaused := false }
        okObj (loadedFeedJson feed)
      | .error e => errObj e
    | "apply_page" =>
      match parsePosts j "posts", parseBackendPage j with
      | .ok posts, .ok page =>
        let locals :=
          match parsePosts j "local" with
          | .ok ls => ls
          | .error _ => []
        let feed : LoadedFeed :=
          { posts := posts
            nextCursor := parseOptStr j "cursor"
            filter := parseFilterField j
            pagingPaused := false }
        okObj (loadedFeedJson (applyBackendPage feed page locals))
      | _, _ =>
        errObj "apply_page requires posts and a backend page"
    | "advance_feed" =>
      match parsePosts j "posts", parseBackendPages j with
      | .ok posts, .ok pages =>
        let locals :=
          match parsePosts j "local" with
          | .ok ls => ls
          | .error _ => []
        let feed : LoadedFeed :=
          { posts := posts
            nextCursor := parseOptStr j "cursor"
            filter := parseFilterField j
            pagingPaused := false }
        let visibleBefore := optNat j "visible_before" (visiblePosts feed).length
        let result := advanceFeedUntilVisiblePostsGrow feed pages locals visibleBefore
        okObj (loadedFeedJson result.1 ++
          [ ("advances", toJson result.2),
            ("max_empty_page_advances", toJson maxEmptyPageAdvances) ])
      | _, _ =>
        errObj "advance_feed requires posts and pages"
    | "skip_empty_pages" =>
      match parseBackendPages j with
      | .ok pages =>
        match skipEmptyPages maxEmptyPageAdvances pages with
        | none =>
          okObj [("page", Json.null), ("max_empty_page_advances", toJson maxEmptyPageAdvances)]
        | some page =>
          okObj [
            ("posts", postsJson page.posts),
            ("next_cursor", optStrJson page.nextCursor),
            ("max_empty_page_advances", toJson maxEmptyPageAdvances)
          ]
      | .error e => errObj e
    | "paginate" =>
      match parsePosts j "posts" with
      | .ok posts =>
        let offset := optNat j "offset" 0
        let pageSize := optNat j "page_size" 20
        let page := paginate posts offset pageSize
        okObj (pageFields page)
      | .error e => errObj e
    | "filter_paginate" =>
      match parsePosts j "posts" with
      | .ok posts =>
        let offset := optNat j "offset" 0
        let pageSize := optNat j "page_size" 20
        let page := filterPaginate posts (parseFilterField j) offset pageSize
        okObj (pageFields page)
      | .error e => errObj e
    | "merged_page" =>
      match parsePosts j "backend", parsePosts j "local" with
      | .ok backend, .ok locals =>
        let offset := optNat j "offset" 0
        let pageSize := optNat j "page_size" 20
        let page := mergedPage backend locals (parseFilterField j) offset pageSize
        okObj (pageFields page ++ uniqueFlags page.items)
      | _, _ =>
        errObj "merged_page requires backend and local arrays"
    | "cap" =>
      match parsePosts j "posts" with
      | .ok posts =>
        let cap := optNat j "cap" DEFAULT_LOCAL_CAP
        let capped := capLocal posts cap
        okObj (("posts", postsJson capped) :: ("cap", toJson cap) :: uniqueFlags capped)
      | .error e => errObj e
    | "prepend_cap" =>
      match parsePosts j "new_posts", parsePosts j "local_posts" with
      | .ok newPosts, .ok localPosts =>
        let cap := optNat j "cap" DEFAULT_LOCAL_CAP
        let capped := prependAndCap newPosts localPosts cap
        okObj (("posts", postsJson capped) :: ("cap", toJson cap) :: uniqueFlags capped)
      | _, _ =>
        errObj "prepend_cap requires new_posts and local_posts arrays"
    | other =>
      errObj s!"unknown op: {other}"

partial def loop (stdin stdout : IO.FS.Stream) : IO Unit := do
  let line ← stdin.getLine
  if line.isEmpty then
    pure ()
  else
    let trimmed := line.trimAscii.toString
    if trimmed.isEmpty then
      loop stdin stdout
    else
      match Json.parse trimmed with
      | .error e =>
        stdout.putStrLn (errObj e).compress
        stdout.flush
        loop stdin stdout
      | .ok j =>
        stdout.putStrLn (handle j).compress
        stdout.flush
        loop stdin stdout

def main : IO Unit := do
  let stdin ← IO.getStdin
  let stdout ← IO.getStdout
  loop stdin stdout
