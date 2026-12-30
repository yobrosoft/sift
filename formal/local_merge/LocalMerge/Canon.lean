/-
URL canonicalization matching iOS `CanonicalURL.key` and
`LocalPostID.canonicalKey`.

Rules mirrored from `ios/SiftCore/Support/CanonicalURL.swift`, including
`URLComponents` decoding and re-encoding:
- only `http` / `https` with a non-empty host succeed
- scheme is lowercased; hosts use ASCII-only lowercasing and trailing dots
  are stripped so non-ASCII lookalikes never fold onto `twitter.com` / `x.com`
- userinfo and fragment are dropped
- default ports 80/443 are stripped; an empty port is treated as absent
- path, query, and host percent-decoding accumulates bytes and interprets
  valid UTF-8, matching Go and Swift; invalid UTF-8 falls back to Latin-1
  so re-encoding restores the original bytes
- valueless query items (`?flag`) stay distinct from empty values (`?flag=`)
- X/Twitter hosts fold to `x.com` and drop `s`/`t` query params
- X/Twitter status paths `/<handle>/status/<id>`, `/i/status/<id>`, and
  `/i/web/status/<id>` rewrite to `https://x.com/i/status/<id>` when the
  URL has no non-default port; `<id>` is 1–20 ASCII digits
- `youtu.be/<id>` and `/shorts/<id>` rewrite to `youtube.com/watch?v=<id>`
- trailing slash is removed when path length > 1; empty path becomes `/`
- `utm_*` and known tracking params are dropped after decoding names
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

def hexValue (c : Char) : Option Nat :=
  if '0' ≤ c && c ≤ '9' then some (c.toNat - '0'.toNat)
  else if 'a' ≤ c && c ≤ 'f' then some (c.toNat - 'a'.toNat + 10)
  else if 'A' ≤ c && c ≤ 'F' then some (c.toNat - 'A'.toNat + 10)
  else none

def hexChar (n : Nat) : Char :=
  if n < 10 then Char.ofNat ('0'.toNat + n)
  else Char.ofNat ('A'.toNat + (n - 10))

def appendCharUTF8 (acc : ByteArray) (c : Char) : ByteArray :=
  acc ++ (String.singleton c).toUTF8

/-- Latin-1 fallback so invalid UTF-8 percent sequences re-encode to the same bytes. -/
def latin1String (bytes : ByteArray) : String :=
  String.ofList (bytes.toList.map fun b => Char.ofNat b.toNat)

/-- Accumulate percent-decoded bytes. Incomplete or invalid escapes stay literal. -/
def percentDecodeBytes : List Char → ByteArray → ByteArray
  | '%' :: a :: b :: rest, acc =>
    match hexValue a, hexValue b with
    | some ha, some hb =>
      percentDecodeBytes rest (acc.push (UInt8.ofNat (ha * 16 + hb)))
    | _, _ =>
      percentDecodeBytes rest (appendCharUTF8 (appendCharUTF8 (appendCharUTF8 acc '%') a) b)
  | c :: rest, acc => percentDecodeBytes rest (appendCharUTF8 acc c)
  | [], acc => acc

/-- Percent-decode `%HH` sequences as UTF-8. Invalid UTF-8 uses a Latin-1 fallback. -/
def percentDecode (s : String) : String :=
  let bytes := percentDecodeBytes s.toList ByteArray.empty
  match String.fromUTF8? bytes with
  | some decoded => decoded
  | none => latin1String bytes

def isUnreserved (c : Char) : Bool :=
  ('A' ≤ c && c ≤ 'Z') ||
  ('a' ≤ c && c ≤ 'z') ||
  ('0' ≤ c && c ≤ '9') ||
  c == '-' || c == '.' || c == '_' || c == '~'

def isPathSafe (c : Char) : Bool :=
  isUnreserved c || c == '/' || c == ':' || c == '@' ||
    c == '!' || c == '$' || c == '&' || c == '\'' ||
    c == '(' || c == ')' || c == '*' || c == '+' ||
    c == ',' || c == ';' || c == '='

/-- Query-item encoding matches `URLComponents`: query-allowed characters except `&` and `=`. -/
def isQuerySafe (c : Char) : Bool :=
  isUnreserved c || c == '/' || c == '?' || c == ':' || c == '@' ||
    c == '!' || c == '$' || c == '\'' ||
    c == '(' || c == ')' || c == '*' || c == '+' ||
    c == ',' || c == ';'

def encodeByte (b : UInt8) : List Char :=
  let n := b.toNat
  ['%', hexChar (n / 16), hexChar (n % 16)]

def encodeChar (safe : Char → Bool) (c : Char) : List Char :=
  let bytes := (String.singleton c).toUTF8
  if bytes.size == 1 && safe c then
    [c]
  else
    bytes.toList.flatMap encodeByte

def percentEncode (safe : Char → Bool) (s : String) : String :=
  String.ofList (s.toList.flatMap (encodeChar safe))

def encodePath (s : String) : String :=
  percentEncode isPathSafe s

def encodeQueryComponent (s : String) : String :=
  percentEncode isQuerySafe s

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

/-- Empty ports such as `example.com:` are treated as absent, matching `URLComponents.port`. -/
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
      else if port.isEmpty then some (host, none)
      else
        match parsePort port with
        | some n => some (host, some n)
        | none => none
    | _ => none

structure QueryItem where
  name : String
  value : Option String
  deriving DecidableEq, Repr, Inhabited

def queryValue (item : QueryItem) : String :=
  item.value.getD ""

def parseQueryPair (raw : String) : QueryItem :=
  match splitOnce raw "=" with
  | none => { name := percentDecode raw, value := none }
  | some (name, value) =>
    { name := percentDecode name, value := some (percentDecode value) }

def parseQuery (raw : String) : List QueryItem :=
  if raw.isEmpty then
    []
  else
    (raw.splitOn "&").filter (fun item => !item.isEmpty) |>.map parseQueryPair

def encodeQueryItem (item : QueryItem) : String :=
  match item.value with
  | none => encodeQueryComponent item.name
  | some value => encodeQueryComponent item.name ++ "=" ++ encodeQueryComponent value

def encodeQuery (items : List QueryItem) : String :=
  String.intercalate "&" (items.map encodeQueryItem)

def queryLe (a b : QueryItem) : Bool :=
  if a.name != b.name then decide (a.name < b.name)
  else decide (queryValue a ≤ queryValue b)

def sortQuery (items : List QueryItem) : List QueryItem :=
  items.mergeSort queryLe

def isTrackingName (name : String) : Bool :=
  let lower := name.toLower
  lower.startsWith "utm_" || trackingParams.contains lower

def stripTracking (items : List QueryItem) : List QueryItem :=
  items.filter (fun item => !isTrackingName item.name)

def dropShareParams (items : List QueryItem) : List QueryItem :=
  items.filter (fun item =>
    let lower := item.name.toLower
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

def isAsciiDigitChar (c : Char) : Bool :=
  '0' ≤ c && c ≤ '9'

/-- ASCII-only lowercase so Unicode letters such as U+017F never match `status`. -/
def asciiLowerChar (c : Char) : Char :=
  if 'A' ≤ c && c ≤ 'Z' then Char.ofNat (c.toNat + 32) else c

def asciiLower (s : String) : String :=
  String.ofList (s.toList.map asciiLowerChar)

def asciiEqualFold (s t : String) : Bool :=
  asciiLower s == asciiLower t

/-- Non-empty ASCII digit string whose length fits a uint64 snowflake id. -/
def isTweetID (id : String) : Bool :=
  let n := id.length
  n ≥ 1 && n ≤ 20 && id.toList.all isAsciiDigitChar

def stripAllTrailingSlashesFuel : Nat → String → String
  | 0, s => s
  | n + 1, s =>
    if s.length > 1 && s.endsWith "/" then
      stripAllTrailingSlashesFuel n (s.dropEnd 1).toString
    else
      s

def stripAllTrailingSlashes (path : String) : String :=
  stripAllTrailingSlashesFuel path.length path

/-- Extract a tweet id from `/<handle>/status/<id>` or `/i/web/status/<id>`. -/
def xStatusID (path : String) : Option String :=
  let normalized := stripAllTrailingSlashes (if path.isEmpty then "/" else path)
  if !normalized.startsWith "/" then
    none
  else
    match ((normalized.drop 1).toString.splitOn "/") with
    | [handle, status, id] =>
      if !handle.isEmpty && asciiEqualFold status "status" && isTweetID id then
        some id
      else
        none
    | [i, web, status, id] =>
      if asciiEqualFold i "i" && asciiEqualFold web "web" && asciiEqualFold status "status" && isTweetID id then
        some id
      else
        none
    | _ => none

def rewritePlatform (host path : String) (items : List QueryItem) :
    String × String × List QueryItem :=
  match host with
  | "x.com" | "twitter.com" | "www.twitter.com" | "mobile.twitter.com"
  | "www.x.com" | "mobile.x.com" =>
    ("x.com", path, dropShareParams items)
  | "youtu.be" =>
    let id := trimSlashes path
    if !id.isEmpty && !containsSlash id then
      ("youtube.com", "/watch",
        (items.filter (fun item => item.name != "v")) ++ [{ name := "v", value := some id }])
    else
      (host, path, items)
  | "www.youtube.com" | "m.youtube.com" | "youtube.com" =>
    if path.startsWith "/shorts/" then
      let id := trimSlashes (dropPrefix path "/shorts/")
      if !id.isEmpty && !containsSlash id then
        ("youtube.com", "/watch",
          (items.filter (fun item => item.name != "v")) ++ [{ name := "v", value := some id }])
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

def portIsDefaultOrAbsent (scheme : String) (port : Option Nat) : Bool :=
  match port with
  | none => true
  | some n => defaultPort scheme == some n

/-- Collapse matching X status URLs onto `https://x.com/i/status/<id>`. -/
def rewriteXStatus (scheme host : String) (port : Option Nat) (path : String) :
    String × Option Nat × String :=
  if host == "x.com" && portIsDefaultOrAbsent scheme port then
    match xStatusID path with
    | some id => ("https", none, "/i/status/" ++ id)
    | none => (scheme, port, path)
  else
    (scheme, port, path)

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
        let host1 := dropTrailingDots (asciiLower (percentDecode hostRaw))
        if host1.isEmpty then
          none
        else
          let items0 := parseQuery queryRaw
          let rewritten := rewritePlatform host1 (percentDecode path0) items0
          let host := rewritten.1
          let statusRewrite := rewriteXStatus scheme host port rewritten.2.1
          let scheme := statusRewrite.1
          let port := statusRewrite.2.1
          let path := encodePath (normalizePath statusRewrite.2.2)
          let items := sortQuery (stripTracking rewritten.2.2)
          let query := if items.isEmpty then "" else "?" ++ encodeQuery items
          some (scheme ++ "://" ++ host ++ renderPort scheme port ++ path ++ query)

/-- `LocalPostID.canonicalKey`: canonical URL, else the original string. -/
def canonicalKey (url : String) : String :=
  match canonicalize url with
  | some key => key
  | none => url

end LocalMerge
