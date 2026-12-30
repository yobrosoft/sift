#!/usr/bin/env python3
"""Self-contained local-merge-oracle tests: golden NDJSON plus property checks."""

from __future__ import annotations

import json
import os
import random
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REPO = Path(__file__).resolve().parents[3]
ORACLE = Path(os.environ.get("SIFT_LOCAL_MERGE_ORACLE", ROOT / ".lake/build/bin/local-merge-oracle"))
GOLDEN = Path(__file__).resolve().parent / "golden.ndjson"
CANONICAL_URLS = REPO / "testdata" / "canonical_urls.json"
DEFAULT_CAP = 200
PLATFORMS = ["x", "youtube", "rss", "instagram", "tiktok", "web", "hackernews", "jack"]


class Oracle:
    def __init__(self, path: Path) -> None:
        self.proc = subprocess.Popen(
            [str(path)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )

    def close(self) -> None:
        if self.proc.stdin:
            self.proc.stdin.close()
        self.proc.wait(timeout=5)

    def call(self, payload: dict) -> dict:
        assert self.proc.stdin and self.proc.stdout
        self.proc.stdin.write(json.dumps(payload, separators=(",", ":")) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            err = self.proc.stderr.read() if self.proc.stderr else ""
            raise RuntimeError(f"oracle closed stdout: {err}")
        return json.loads(line)


def fail(msg: str) -> None:
    raise AssertionError(msg)


def expect(cond: bool, msg: str) -> None:
    if not cond:
        fail(msg)


def post(pid: str, url: str, published: int, curated: int, platform: str = "web") -> dict:
    return {
        "id": pid,
        "url": url,
        "platform": platform,
        "published_at_ns": published,
        "curated_at_ns": curated,
    }


def ids_of(posts: list[dict]) -> list[str]:
    return [item["id"] for item in posts]


def keys_of(posts: list[dict]) -> list[str]:
    return [item["canonical_key"] for item in posts]


def chrono_sorted(posts: list[dict]) -> bool:
    for left, right in zip(posts, posts[1:]):
        if left["curated_at_ns"] < right["curated_at_ns"]:
            return False
        if left["curated_at_ns"] != right["curated_at_ns"]:
            continue
        if left["published_at_ns"] < right["published_at_ns"]:
            return False
        if (
            left["published_at_ns"] == right["published_at_ns"]
            and left["id"] > right["id"]
        ):
            return False
    return True


def check_golden(oracle: Oracle) -> int:
    n = 0
    with GOLDEN.open() as fh:
        for raw in fh:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            rec = json.loads(line)
            got = oracle.call(rec["request"])
            expect(got.get("ok") is True, f"golden op failed: {rec['request']} -> {got}")
            for key, value in rec["expect"].items():
                expect(got.get(key) == value, f"golden mismatch {key}: expected {value!r} got {got.get(key)!r} in {got}")
            n += 1
    return n


def check_swift_merge_cases(oracle: Oracle) -> None:
    merged = oracle.call({
        "op": "merge",
        "backend": [
            post("backend-new", "https://example.com/backend-new", 300, 200),
            post("backend-old", "https://example.com/backend-old", 50, 150),
        ],
        "local": [post("local-old", "https://example.com/local-old", 100, 400)],
    })
    expect(ids_of(merged["posts"]) == ["local-old", "backend-new", "backend-old"], f"newer curated local order: {merged}")

    merged = oracle.call({
        "op": "merge",
        "backend": [
            post("backend-new", "https://example.com/backend-new", 250, 220),
            post("backend-old", "https://example.com/backend-old", 100, 200),
        ],
        "local": [post("local-new", "https://example.com/local-new", 300, 400)],
    })
    expect(ids_of(merged["posts"]) == ["local-new", "backend-new", "backend-old"], f"newer local order: {merged}")

    merged = oracle.call({
        "op": "merge",
        "backend": [post("backend-newer-published", "https://example.com/backend-newer-published", 800, 200)],
        "local": [post("local-newly-curated", "https://example.com/local-newly-curated", 50, 900)],
    })
    expect(
        ids_of(merged["posts"]) == ["local-newly-curated", "backend-newer-published"],
        f"newly curated older publishedAt lands first: {merged}",
    )

    merged = oracle.call({
        "op": "merge",
        "backend": [
            post("backend-older-curated", "https://example.com/backend-older-curated", 300, 310),
            post("backend-same-curated", "https://example.com/backend-same-curated", 300, 320),
        ],
        "local": [
            post("local-same-curated", "https://example.com/local-same-curated", 300, 320),
            post("local-newer-curated", "https://example.com/local-newer-curated", 300, 330),
        ],
    })
    expect(
        ids_of(merged["posts"]) == [
            "local-newer-curated",
            "backend-same-curated",
            "local-same-curated",
            "backend-older-curated",
        ],
        f"curated/id tie break: {merged}",
    )

    merged = oracle.call({
        "op": "merge",
        "backend": [post("backend-keep", "https://example.com/story/?utm_source=feed", 200, 210)],
        "local": [
            post("local-old", "https://example.com/local-old", 100, 110),
            post("local-dup-url", "https://example.com/story#comments", 400, 410),
            post("backend-keep", "https://example.com/other", 500, 510),
            post("local-new", "https://example.com/local-new", 300, 310),
        ],
    })
    expect(ids_of(merged["posts"]) == ["local-new", "backend-keep", "local-old"], f"dedup merge: {merged}")
    expect(merged["posts"][1]["url"] == "https://example.com/story/?utm_source=feed", f"backend url kept: {merged}")

    appended = oracle.call({
        "op": "appending",
        "existing": [
            post("kept", "https://example.com/kept", 200, 210),
            post("local-story", "https://example.com/local", 100, 400),
        ],
        "incoming": [
            post("backend-local", "https://example.com/local/?utm_source=feed", 50, 500),
            post("page-2-newer", "https://example.com/page-2-newer", 900, 220),
        ],
    })
    expect(ids_of(appended["posts"]) == ["kept", "backend-local", "page-2-newer"], f"append replace: {appended}")

    id_first = oracle.call({
        "op": "appending",
        "existing": [
            post("local-k", "https://example.com/k", 1, 1),
            post("bid", "https://example.com/other", 1, 1),
        ],
        "incoming": [post("bid", "https://example.com/k", 2, 2)],
    })
    expect(ids_of(id_first["posts"]) == ["local-k", "bid"], f"id lookup must win over key lookup: {id_first}")
    expect(id_first["posts"][1]["url"] == "https://example.com/other", f"id match must not replace the key row: {id_first}")


def check_shared_canonical_urls(oracle: Oracle) -> int:
    payload = json.loads(CANONICAL_URLS.read_text())
    cases = payload["cases"]
    expect(len(cases) > 0, "shared canonical URL fixture has no cases")
    for case in cases:
        got = oracle.call({"op": "canonical_key", "url": case["input"]})
        expect(got.get("ok") is True, f"shared fixture op failed: {case['input']}: {got}")
        if case["canonical"] is None:
            expect(
                got.get("canonicalized") is False,
                f"shared fixture {case['name']}: {case['input']} should have been rejected: {got}",
            )
            continue
        expect(
            got.get("canonicalized") is True,
            f"shared fixture {case['name']}: {case['input']} was not canonicalized: {got}",
        )
        expect(
            got.get("canonical_key") == case["canonical"],
            f"shared fixture {case['name']}: {case['input']} -> {got.get('canonical_key')!r}, want {case['canonical']!r}",
        )
        again = oracle.call({"op": "canonical_key", "url": case["canonical"]})
        expect(again.get("ok") is True, f"shared fixture idempotence op failed: {case['canonical']}: {again}")
        expect(
            again.get("canonical_key") == case["canonical"],
            f"shared fixture {case['name']} is not idempotent: {case['canonical']!r} -> {again.get('canonical_key')!r}",
        )
    return len(cases)


def check_canon_properties(oracle: Oracle) -> None:
    watch = oracle.call({"op": "canonical_key", "url": "https://youtube.com/watch?v=abc123"})
    for url in [
        "https://www.youtube.com/watch?v=abc123",
        "https://youtu.be/abc123?si=sharetoken",
        "https://m.youtube.com/shorts/abc123?feature=share",
    ]:
        got = oracle.call({"op": "canonical_key", "url": url})
        expect(got["canonical_key"] == watch["canonical_key"], f"youtube fold {url}: {got}")
    fallback = oracle.call({"op": "canonical_key", "url": "not-a-url"})
    expect(fallback["canonical_key"] == "not-a-url", f"canonical fallback: {fallback}")

    status = oracle.call({"op": "canonical_key", "url": "https://x.com/i/status/99"})
    for url in [
        "https://x.com/joel/status/99",
        "https://twitter.com/joel/status/99/",
        "https://www.twitter.com/joel/status/99?s=20&t=sharetoken",
        "https://mobile.x.com/i/web/status/99",
        "http://x.com/i/status/99",
    ]:
        got = oracle.call({"op": "canonical_key", "url": url})
        expect(got["canonical_key"] == status["canonical_key"], f"x status fold {url}: {got}")
        expect(got["canonical_key"] == "https://x.com/i/status/99", f"x status canonical {url}: {got}")

    cases = {
        "https://example.com/a%2Fb": "https://example.com/a/b",
        "https://example.com/?q=%41": "https://example.com/?q=A",
        "https://example.com/?%75tm_source=x&a=1": "https://example.com/?a=1",
        "https://example.com/?flag": "https://example.com/?flag",
        "https://example.com/?flag=": "https://example.com/?flag=",
        "https://example.com:": "https://example.com/",
        "https://example.com:/x": "https://example.com/x",
    }
    for url, expected in cases.items():
        got = oracle.call({"op": "canonical_key", "url": url})
        expect(got["canonical_key"] == expected, f"URLComponents case {url}: {got}")

    encoded = oracle.call({
        "op": "merge",
        "backend": [post("backend", "https://example.com/a/b", 2, 2)],
        "local": [post("local-enc", "https://example.com/a%2Fb", 3, 3)],
    })
    expect(ids_of(encoded["posts"]) == ["backend"], f"percent-encoded path must dedupe: {encoded}")

    flags = oracle.call({
        "op": "merge",
        "backend": [post("backend", "https://example.com/?flag", 2, 2)],
        "local": [post("local-empty", "https://example.com/?flag=", 3, 3)],
    })
    expect(ids_of(flags["posts"]) == ["local-empty", "backend"], f"valueless vs empty query must stay distinct: {flags}")


def random_posts(rng: random.Random, n: int, prefix: str) -> list[dict]:
    posts = []
    for i in range(n):
        posts.append(post(
            f"{prefix}-{i}",
            f"https://{prefix}.example/{i}",
            rng.randint(0, 50),
            rng.randint(0, 50),
            rng.choice(PLATFORMS),
        ))
    return posts


def check_merge_properties(oracle: Oracle) -> None:
    rng = random.Random(35)
    for trial in range(40):
        backend = random_posts(rng, rng.randint(0, 12), f"b{trial}")
        locals_ = random_posts(rng, rng.randint(0, 12), f"l{trial}")
        if backend:
            locals_.append(post(backend[0]["id"], f"https://dup-id.example/{trial}", 99, 99))
            locals_.append(post(f"dup-url-{trial}", backend[0]["url"] + "?utm_source=feed", 98, 98))
        got = oracle.call({"op": "merge", "backend": backend, "local": locals_})
        expect(got["ok"] is True, f"merge failed: {got}")
        merged = got["posts"]
        expect(got["unique_ids"] is True, f"merge ids not unique: {got}")
        expect(got["unique_keys"] is True, f"merge keys not unique: {got}")
        expect(len(ids_of(merged)) == len(set(ids_of(merged))), f"duplicate merge ids: {merged}")
        expect(len(keys_of(merged)) == len(set(keys_of(merged))), f"duplicate merge keys: {merged}")
        expect(chrono_sorted(merged), f"merge not chrono sorted: {merged}")
        backend_ids = set(ids_of(backend))
        expect(backend_ids <= set(ids_of(merged)), f"backend post dropped: {got}")
        if backend:
            expect(f"dup-url-{trial}" not in ids_of(merged), f"canonical URL duplicate kept: {got}")
            expect(backend[0]["id"] in ids_of(merged), f"backend id missing: {got}")
        expect(len(merged) <= len(backend) + len(locals_), f"merge grew: {got}")


def check_dedup_sort_properties(oracle: Oracle) -> None:
    posts = [
        post("a", "https://example.com/a", 1, 1),
        post("a", "https://example.com/other", 9, 9),
        post("b", "https://example.com/a?utm_campaign=x", 8, 8),
        post("c", "https://example.com/c", 3, 3),
        post("d", "https://example.com/d", 3, 4),
    ]
    deduped = oracle.call({"op": "dedup", "posts": posts})
    expect(ids_of(deduped["posts"]) == ["a", "c", "d"], f"dedup first-wins: {deduped}")
    expect(deduped["unique_ids"] and deduped["unique_keys"], f"dedup uniqueness: {deduped}")

    sorted_posts = oracle.call({"op": "sort", "posts": posts})
    expect(chrono_sorted(sorted_posts["posts"]), f"sort chrono: {sorted_posts}")
    expect(sorted_posts["posts"][0]["id"] == "a" and sorted_posts["posts"][1]["id"] == "b", f"sort newest: {sorted_posts}")

    older_published_newer_curated = oracle.call({
        "op": "sort",
        "posts": [
            post("newer-published", "https://example.com/newer-published", 90, 10),
            post("newly-curated", "https://example.com/newly-curated", 10, 90),
        ],
    })
    expect(
        ids_of(older_published_newer_curated["posts"]) == ["newly-curated", "newer-published"],
        f"newly curated older publishedAt sorts first: {older_published_newer_curated}",
    )
    again = oracle.call({"op": "sort", "posts": posts})
    expect(ids_of(again["posts"]) == ids_of(sorted_posts["posts"]), "sort must be deterministic")


def check_cursor_pagination_properties(oracle: Oracle) -> None:
    expect(oracle.call({"op": "normalize_cursor", "cursor": None})["has_more"] is False, "nil cursor exhausted")
    expect(oracle.call({"op": "normalize_cursor", "cursor": ""})["has_more"] is False, "empty cursor exhausted")
    expect(oracle.call({"op": "normalize_cursor", "cursor": "   "})["has_more"] is False, "whitespace cursor exhausted")
    trimmed = oracle.call({"op": "normalize_cursor", "cursor": "  scan-2  "})
    expect(trimmed["has_more"] is True and trimmed["cursor"] == "scan-2", f"cursor trim: {trimmed}")

    loaded = [
        post("yt", "https://example.com/yt", 5, 5, "youtube"),
        post("hn-old", "https://example.com/hn-old", 1, 1, "hackernews"),
    ]
    visible = oracle.call({
        "op": "visible_posts",
        "posts": loaded,
        "filter": "hackernews",
        "next_cursor": "c0",
    })
    expect(ids_of(visible["visible"]) == ["hn-old"], f"visiblePosts filters loaded posts: {visible}")
    expect(visible["has_more"] is True, f"non-empty cursor has more: {visible}")

    skipped = oracle.call({
        "op": "skip_empty_pages",
        "pages": [
            {"posts": [], "next_cursor": "scan-2"},
            {"posts": [], "next_cursor": "scan-3"},
            {"posts": [post("visible", "https://example.com/visible", 9, 9)], "next_cursor": None},
        ],
    })
    expect(ids_of(skipped["posts"]) == ["visible"], f"skip empty pages: {skipped}")
    expect(skipped["max_empty_page_advances"] == 10, f"empty-page bound: {skipped}")

    advanced = oracle.call({
        "op": "advance_feed",
        "posts": loaded,
        "cursor": "c0",
        "filter": "hackernews",
        "visible_before": 1,
        "local": [],
        "pages": [
            {"posts": [post("yt2", "https://example.com/yt2", 6, 6, "youtube")], "next_cursor": "c1"},
            {"posts": [post("hn-new", "https://example.com/hn-new", 8, 8, "hackernews")], "next_cursor": "c2"},
        ],
    })
    expect(advanced["advances"] == 2, f"advance until visible grows: {advanced}")
    expect(ids_of(advanced["visible"]) == ["hn-old", "hn-new"], f"visible grew without resorting loaded order: {advanced}")
    expect(ids_of(advanced["posts"]) == ["yt", "hn-old", "yt2", "hn-new"], f"append preserves loaded order: {advanced}")
    expect(advanced["advances"] <= advanced["max_empty_page_advances"], f"advance bound: {advanced}")

    many_pages = [
        {"posts": [post(f"yt-{i}", f"https://example.com/yt-{i}", i, i, "youtube")], "next_cursor": f"c{i+1}"}
        for i in range(12)
    ]
    bounded = oracle.call({
        "op": "advance_feed",
        "posts": loaded,
        "cursor": "c0",
        "filter": "hackernews",
        "visible_before": 1,
        "local": [],
        "pages": many_pages,
    })
    expect(bounded["advances"] <= 10, f"maxEmptyPageAdvances bound: {bounded}")
    expect(bounded["visible_count"] == 1, f"filter still waiting after bound: {bounded}")
    expect(bounded["paging_paused"] is True, f"pause after bound: {bounded}")


def check_filter_paginate_properties(oracle: Oracle) -> None:
    backend = [
        post("hn-new", "https://example.com/hn-new", 50, 50, "hackernews"),
        post("yt-mid", "https://example.com/yt-mid", 40, 40, "youtube"),
        post("hn-old", "https://example.com/hn-old", 10, 10, "hackernews"),
    ]
    locals_ = [
        post("local-hn", "https://example.com/local-hn", 45, 45, "hackernews"),
        post("local-web", "https://example.com/local-web", 60, 60, "web"),
    ]
    merged = oracle.call({"op": "merge", "backend": backend, "local": locals_})["posts"]
    filtered = oracle.call({"op": "filter", "filter": "hackernews", "posts": merged})
    expect(ids_of(filtered["posts"]) == ["hn-new", "local-hn", "hn-old"], f"hn filter: {filtered}")
    expect(all(item["platform"] == "hackernews" for item in filtered["posts"]), f"filter leaked: {filtered}")
    expect(chrono_sorted(filtered["posts"]), f"filter lost order: {filtered}")

    page1 = oracle.call({
        "op": "merged_page",
        "backend": backend,
        "local": locals_,
        "filter": "hackernews",
        "offset": 0,
        "page_size": 2,
    })
    expect(ids_of(page1["items"]) == ["hn-new", "local-hn"], f"page1: {page1}")
    expect(page1["has_more"] is True and page1["next_offset"] == 2, f"page1 cursor: {page1}")
    expect(page1["length"] <= 2, f"page size bound: {page1}")
    expect(page1["unique_ids"] is True, f"page uniqueness: {page1}")

    page2 = oracle.call({
        "op": "merged_page",
        "backend": backend,
        "local": locals_,
        "filter": "hackernews",
        "offset": page1["next_offset"],
        "page_size": 2,
    })
    expect(ids_of(page2["items"]) == ["hn-old"], f"page2: {page2}")
    expect(page2["has_more"] is False and page2["next_offset"] is None, f"page2 cursor: {page2}")
    expect(chrono_sorted(page1["items"] + page2["items"]), "paged feed lost order")
    expect(ids_of(page1["items"] + page2["items"]) == ids_of(filtered["posts"]), "pages must reconstruct filter")

    empty = oracle.call({"op": "paginate", "posts": merged, "offset": 0, "page_size": 0})
    expect(empty["items"] == [] and empty["has_more"] is False, f"zero page size: {empty}")

    rng = random.Random(7)
    for trial in range(25):
        posts = random_posts(rng, rng.randint(0, 20), f"p{trial}")
        sorted_posts = oracle.call({"op": "sort", "posts": posts})["posts"]
        page_size = rng.randint(1, 6)
        collected: list[dict] = []
        offset = 0
        seen_offsets = set()
        while True:
            expect(offset not in seen_offsets, "pagination cursor loop")
            seen_offsets.add(offset)
            page = oracle.call({
                "op": "filter_paginate",
                "posts": sorted_posts,
                "filter": "all",
                "offset": offset,
                "page_size": page_size,
            })
            expect(page["length"] <= page_size, f"page exceeded size: {page}")
            expect(chrono_sorted(page["items"]), f"page unsorted: {page}")
            collected.extend(page["items"])
            if not page["has_more"]:
                expect(page["next_offset"] is None, f"terminal cursor: {page}")
                break
            expect(isinstance(page["next_offset"], int), f"missing next offset: {page}")
            expect(page["next_offset"] > offset, f"cursor did not advance: {page}")
            offset = page["next_offset"]
        expect(ids_of(collected) == ids_of(sorted_posts), f"pagination reconstruction trial {trial}")


def check_cap_properties(oracle: Oracle) -> None:
    posts = [post(f"p{i}", f"https://example.com/{i}", 1000 - i, 1000 - i) for i in range(250)]
    capped = oracle.call({"op": "cap", "posts": posts})
    expect(capped["cap"] == DEFAULT_CAP, f"default cap: {capped}")
    expect(capped["length"] == DEFAULT_CAP, f"default cap length: {capped}")
    expect(ids_of(capped["posts"]) == [f"p{i}" for i in range(DEFAULT_CAP)], f"cap keeps prefix/newest: {capped}")
    expect(capped["unique_ids"] is True, f"cap uniqueness: {capped}")

    small = oracle.call({"op": "cap", "cap": 3, "posts": posts[:2]})
    expect(small["length"] == 2, f"cap below size: {small}")

    new_posts = [post(f"n{i}", f"https://new.example/{i}", 2000 - i, 2000 - i) for i in range(5)]
    existing = [post(f"e{i}", f"https://old.example/{i}", 100 - i, 100 - i) for i in range(10)]
    prepended = oracle.call({"op": "prepend_cap", "cap": 6, "new_posts": new_posts, "local_posts": existing})
    expect(prepended["length"] == 6, f"prepend cap length: {prepended}")
    expect(ids_of(prepended["posts"])[:5] == [f"n{i}" for i in range(5)], f"newest locals kept: {prepended}")
    expect("e0" in ids_of(prepended["posts"]), f"next existing kept: {prepended}")
    expect("e9" not in ids_of(prepended["posts"]), f"oldest evicted: {prepended}")

    rng = random.Random(200)
    for trial in range(20):
        cap = rng.randint(0, 30)
        incoming = random_posts(rng, rng.randint(0, 20), f"cnew{trial}")
        prior = random_posts(rng, rng.randint(0, 20), f"cold{trial}")
        got = oracle.call({"op": "prepend_cap", "cap": cap, "new_posts": incoming, "local_posts": prior})
        expect(got["length"] <= cap, f"cap violated: {got}")
        expect(got["unique_ids"] is True, f"cap uniqueness trial {trial}: {got}")
        combined = incoming + prior
        expect(ids_of(got["posts"]) == ids_of(combined[:cap]), f"cap is prefix trial {trial}: {got}")


def main() -> int:
    if not ORACLE.is_file() or not os.access(ORACLE, os.X_OK):
        print(f"missing oracle binary: {ORACLE}", file=sys.stderr)
        return 1
    oracle = Oracle(ORACLE)
    try:
        golden = check_golden(oracle)
        shared = check_shared_canonical_urls(oracle)
        check_swift_merge_cases(oracle)
        check_canon_properties(oracle)
        check_merge_properties(oracle)
        check_dedup_sort_properties(oracle)
        check_cursor_pagination_properties(oracle)
        check_filter_paginate_properties(oracle)
        check_cap_properties(oracle)
    finally:
        oracle.close()
    print(f"local-merge oracle tests passed ({golden} golden cases + {shared} shared URL cases + property checks)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
