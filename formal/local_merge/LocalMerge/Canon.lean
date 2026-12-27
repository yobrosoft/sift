/-
URL canonicalization matching iOS `CanonicalURL.key` and
`LocalPostID.canonicalKey`.

Rules mirrored from `ios/SiftCore/Support/CanonicalURL.swift`:
- only `http` / `https` with a non-empty host succeed
- scheme and host are lowercased; trailing host dots are stripped
- userinfo and fragment are dropped
- default ports 80/443 are stripped
- X/Twitter hosts fold to `x.com` and drop `s`/`t` query params
- `youtu.be/<id>` and `/shorts/<id>` rewrite to `youtube.com/watch?v=<id>`
- trailing slash is removed when path length > 1; empty path becomes `/`
- `utm_*` and known tracking params are dropped
- remaining query items are sorted by name, then value

`canonicalKey` falls back to the original URL string when canonicalization
fails, matching `LocalPostID.canonicalKey`.
-/

namespace LocalMerge

def trackingParams : List String :=
  [ "fbclid", "gclid", "gclsrc", "dclid", "msclkid", "mc_cid", "mc_eid",
    "igshid", "igsh", "si", "feature", "ref", "ref_src", "ref_url",
    "_hsenc", "_hsmi", "mkt_tok", "oly_anon_id", "oly_enc_id",
    "vero_conv", "vero_id", "wickedid", "yclid", "_openstat", "spm", "scm" ]

def dropPrefix (s pre : String) : String :=
  if s.startsWith pre then (s.drop pre.length).toString else s

def dropTrailingDotsFuel : Nat → String → String
  | 0, host => host
  | n + 1, host =>
    if host.endsWith "." then
      dropTrailingDotsFuel n (host.dropEnd 1).toString
    else
      host

def dropTrailingDots (host : String) : String :=
  dropTrailingDotsFuel host.length host

def splitOnce (s sep : String) : Option (String × String) :=
  match s.splitOn sep with
  | [] => none
  | [_] => none
  | head :: tail => some (head, String.intercalate sep tail)

def splitFirst (s : String) (pred : Char → Bool) : String × String :=
  let rec go (acc : List Char) : List Char → String × String
    | [] => (String.ofList acc.reverse, "")
    | c :: cs =>
      if pred c then
        (String.ofList acc.reverse, String.ofList (c :: cs))
      else
        go (c :: acc) cs
  go [] s.toList

def parsePort (raw : String) : Option Nat :=
  if raw.isEmpty then
    none
  else
    raw.toList.foldl
      (fun acc c =>
        match acc with
        | none => none
        | some n =>
          if c.isDigit then
            some (n * 10 + (c.toNat - '0'.toNat))
          else
            none)
      (some 0)

def parseHostPort (authority : String) : Option (String × Option Nat) :=
  let hostPort :=
    match authority.splitOn "@" with
    | [] => authority
    | parts => parts.getLast!
  if hostPort.startsWith "[" then
    none
  else
    match hostPort.splitOn ":" with
    | [host] =>
      if host.isEmpty then none else some (host, none)
    | [host, port] =>
      if host.isEmpty then none
      else
        match parsePort port with
        | some n => some (host, some n)
        | none => none
    | _ => none

def parseQueryPair (raw : String) : String × String :=
  match raw.splitOn "=" with
  | [] => ("", "")
  | name :: rest =>
    if rest.isEmpty then (name, "")
    else (name, String.intercalate "=" rest)

def parseQuery (raw : String) : List (String × String) :=
  if raw.isEmpty then
    []
  else
    (raw.splitOn "&").filter (fun item => !item.isEmpty) |>.map parseQueryPair

def encodeQuery (items : List (String × String)) : String :=
  String.intercalate "&" (items.map fun item => item.1 ++ "=" ++ item.2)

def queryLe (a b : String × String) : Bool :=
  if a.1 != b.1 then decide (a.1 < b.1) else decide (a.2 ≤ b.2)

def sortQuery (items : List (String × String)) : List (String × String) :=
  items.mergeSort queryLe

def isTrackingName (name : String) : Bool :=
  let lower := name.toLower
  lower.startsWith "utm_" || trackingParams.contains lower

def stripTracking (items : List (String × String)) : List (String × String) :=
  items.filter (fun item => !isTrackingName item.1)

def dropShareParams (items : List (String × String)) : List (String × String) :=
  items.filter (fun item =>
    let lower := item.1.toLower
    lower != "s" && lower != "t")

def dropStartSlashesFuel : Nat → String → String
  | 0, s => s
  | n + 1, s =>
    if s.startsWith "/" then dropStartSlashesFuel n (s.drop 1).toString else s

def dropEndSlashesFuel : Nat → String → String
  | 0, s => s
  | n + 1, s =>
    if s.endsWith "/" then dropEndSlashesFuel n (s.dropEnd 1).toString else s

def trimSlashes (s : String) : String :=
  dropEndSlashesFuel s.length (dropStartSlashesFuel s.length s)

def containsSlash (s : String) : Bool :=
  s.contains '/'

def rewritePlatform (host path : String) (items : List (String × String)) :
    String × String × List (String × String) :=
  match host with
  | "x.com" | "twitter.com" | "www.twitter.com" | "mobile.twitter.com"
  | "www.x.com" | "mobile.x.com" =>
    ("x.com", path, dropShareParams items)
  | "youtu.be" =>
    let id := trimSlashes path
    if !id.isEmpty && !containsSlash id then
      ("youtube.com", "/watch",
        (items.filter (fun item => item.1 != "v")) ++ [("v", id)])
    else
      (host, path, items)
  | "www.youtube.com" | "m.youtube.com" | "youtube.com" =>
    if path.startsWith "/shorts/" then
      let id := trimSlashes (dropPrefix path "/shorts/")
      if !id.isEmpty && !containsSlash id then
        ("youtube.com", "/watch",
          (items.filter (fun item => item.1 != "v")) ++ [("v", id)])
      else
        ("youtube.com", path, items)
    else
      ("youtube.com", path, items)
  | _ => (host, path, items)

def normalizePath (path : String) : String :=
  let withSlash := if path.isEmpty then "/" else path
  if withSlash.length > 1 && withSlash.endsWith "/" then
    (withSlash.dropEnd 1).toString
  else
    withSlash

def defaultPort (scheme : String) : Option Nat :=
  if scheme == "http" then some 80
  else if scheme == "https" then some 443
  else none

def renderPort (scheme : String) (port : Option Nat) : String :=
  match port with
  | none => ""
  | some n =>
    match defaultPort scheme with
    | some d => if n == d then "" else ":" ++ toString n
    | none => ":" ++ toString n

/-- Canonical URL key, or `none` when the URL is not http(s) with a host. -/
def canonicalize (raw : String) : Option String :=
  match splitOnce raw "://" with
  | none => none
  | some (schemeRaw, rest0) =>
    let scheme := schemeRaw.toLower
    if scheme != "http" && scheme != "https" then
      none
    else
      let noFrag :=
        match splitOnce rest0 "#" with
        | some (before, _) => before
        | none => rest0
      let (beforeQuery, queryRaw) :=
        match splitOnce noFrag "?" with
        | some (before, query) => (before, query)
        | none => (noFrag, "")
      let (authority, path0) := splitFirst beforeQuery (fun c => c == '/')
      match parseHostPort authority with
      | none => none
      | some (hostRaw, port) =>
        let host1 := dropTrailingDots hostRaw.toLower
        if host1.isEmpty then
          none
        else
          let items0 := parseQuery queryRaw
          let rewritten := rewritePlatform host1 path0 items0
          let host := rewritten.1
          let path := normalizePath rewritten.2.1
          let items := sortQuery (stripTracking rewritten.2.2)
          let query := if items.isEmpty then "" else "?" ++ encodeQuery items
          some (scheme ++ "://" ++ host ++ renderPort scheme port ++ path ++ query)

/-- `LocalPostID.canonicalKey`: canonical URL, else the original string. -/
def canonicalKey (url : String) : String :=
  match canonicalize url with
  | some key => key
  | none => url

end LocalMerge
