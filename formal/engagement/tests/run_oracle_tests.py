#!/usr/bin/env python3
"""Self-contained engagement-oracle tests: golden NDJSON plus property checks."""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ORACLE = Path(os.environ.get("SIFT_ENGAGEMENT_ORACLE", ROOT / ".lake/build/bin/engagement-oracle"))
GOLDEN = Path(__file__).resolve().parent / "golden.ndjson"

W_MAX = 1_000_000
HALF_LIFE = 3 * 24 * 60 * 60 * 1_000_000_000
PRUNE = 50_000
DAY = 24 * 60 * 60 * 1_000_000_000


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
                if key == "found" or key in got:
                    expect(got.get(key) == value, f"golden mismatch {key}: expected {value!r} got {got.get(key)!r} in {got}")
                elif key == "found":
                    expect(got.get("found") == value, f"golden missing found: {got}")
            n += 1
    return n


def check_decay_properties(oracle: Oracle) -> None:
    oracle.call({"op": "reset"})
    start = oracle.call({"op": "decay", "weight": W_MAX, "elapsed_ns": 0})
    expect(start["weight"] == W_MAX, f"zero elapsed must keep weight: {start}")

    prev = W_MAX
    for day in range(0, 15):
        got = oracle.call({"op": "decay", "weight": W_MAX, "elapsed_ns": day * DAY})
        expect(got["ok"] is True, f"decay failed: {got}")
        expect(0 <= got["weight"] <= W_MAX, f"decay out of bounds: {got}")
        expect(got["weight"] <= prev, f"decay not monotone at day {day}: {got}")
        if day > 0:
            expect(got["weight"] < W_MAX, f"positive elapsed must strictly decay: {got}")
        prev = got["weight"]

    half = oracle.call({"op": "decay", "weight": W_MAX, "elapsed_ns": HALF_LIFE})
    expect(half["weight"] == W_MAX // 2, f"3-day half-life must halve: {half}")

    pruned = False
    for day in range(0, 60):
        got = oracle.call({"op": "decay", "weight": W_MAX, "elapsed_ns": day * DAY})
        if got["weight"] < PRUNE:
            pruned = True
            break
    expect(pruned, "unengaged weight never fell below prune threshold")

    boosted = oracle.call({"op": "reengage", "weight": 100_000, "boost": 50_000})
    expect(boosted["weight"] == 150_000, f"reengage should add boost: {boosted}")
    clamped = oracle.call({"op": "reengage", "weight": 990_000, "boost": 50_000})
    expect(clamped["weight"] == W_MAX, f"reengage must clamp to W_MAX: {clamped}")
    expect(0 <= clamped["weight"] <= W_MAX, "reengage left bounds")


def check_dismiss_properties(oracle: Oracle) -> None:
    oracle.call({"op": "reset"})
    oracle.call({
        "op": "upsert_lead",
        "id": "rss:example.com",
        "weight": 800_000,
        "status": "active",
        "last_engaged_at_ns": 0,
        "metered": False,
    })
    dismissed = oracle.call({"op": "hard_dismiss", "id": "rss:example.com", "now_ns": 10})
    expect(dismissed["found"] is True, f"dismiss missing lead: {dismissed}")
    expect(dismissed["lead"]["status"] == "dismissed", f"dismiss did not stick: {dismissed}")
    expect(dismissed["lead"]["schedulable"] is False, f"dismissed lead still schedulable: {dismissed}")

    events = [
        {"kind": "engage", "id": "rss:example.com", "boost": 500_000, "now_ns": 20},
        {"kind": "tick", "now_ns": 30},
        {"kind": "engage", "id": "rss:example.com", "boost": 900_000, "now_ns": 40},
    ]
    after = oracle.call({"op": "apply_passive", "events": events, "now_ns": 40})
    expect(after["ok"] is True, f"apply_passive failed: {after}")
    snap = oracle.call({"op": "snapshot_lead", "id": "rss:example.com", "now_ns": 40})
    expect(snap["lead"]["status"] == "dismissed", f"passive resurrected lead: {snap}")
    expect(snap["lead"]["schedulable"] is False, f"passive made dismissed lead schedulable: {snap}")
    expect(snap["lead"]["weight"] == 0, f"dismissed weight changed: {snap}")

    sched = oracle.call({"op": "schedule", "n": 10, "now_ns": 40, "core": ["hn", "yt"]})
    expect("rss:example.com" not in sched["scheduled"], f"dismissed lead scheduled: {sched}")
    expect("rss:example.com" not in sched["inferred"], f"dismissed lead inferred: {sched}")


def check_budget_properties(oracle: Oracle) -> None:
    core = [f"core-{i}" for i in range(20)]
    free = [f"free-{i}" for i in range(20)]
    metered = [f"x-{i}" for i in range(20)]
    for n in range(0, 41):
        got = oracle.call({
            "op": "allocate",
            "n": n,
            "core": core,
            "free_leads": free,
            "metered_leads": metered,
        })
        expect(got["ok"] is True, f"allocate failed: {got}")
        expect(got["total"] <= n, f"scheduled more than N={n}: {got}")
        expect(len(got["inferred"]) <= n * 30 // 100, f"inferred exceeded 30% at N={n}: {got}")
        expect(len(got["metered_leads"]) <= n * 10 // 100, f"metered exceeded 10% at N={n}: {got}")
        floor = got["core_floor"]
        if len(core) >= floor:
            expect(len(got["core"]) >= floor, f"core below floor at N={n}: {got}")
        else:
            expect(len(got["core"]) >= len(core), f"scarce core not fully used at N={n}: {got}")
        expect(len(got["core"]) >= min(len(core), floor), f"core reservation missed at N={n}: {got}")

    scarce = oracle.call({
        "op": "allocate",
        "n": 10,
        "core": ["only-core"],
        "free_leads": free,
        "metered_leads": metered,
    })
    expect(scarce["core"] == ["only-core"], f"scarce core should keep the only source: {scarce}")
    expect(len(scarce["inferred"]) <= 3, f"scarce core still leaked extra leads: {scarce}")


def check_merge_properties(oracle: Oracle) -> None:
    visible = [
        {"canonical_url": "https://a.example/1", "timestamp_ns": 10, "pinned": False},
        {"canonical_url": "https://a.example/2", "timestamp_ns": 20, "pinned": True},
        {"canonical_url": "https://a.example/3", "timestamp_ns": 5, "pinned": False},
    ]
    pending = [
        {"canonical_url": "https://a.example/1", "timestamp_ns": 30, "pinned": False},
        {"canonical_url": "https://a.example/4", "timestamp_ns": 40, "pinned": False},
        {"canonical_url": "https://a.example/2", "timestamp_ns": 1, "pinned": False},
    ]
    got = oracle.call({"op": "merge_pending", "visible": visible, "pending": pending, "cap": 200})
    urls = [item["canonical_url"] for item in got["items"]]
    expect(got["unique"] is True, f"merge not unique: {got}")
    expect(len(urls) == len(set(urls)), f"duplicate urls: {urls}")
    expect(got["length"] <= 200, f"merge exceeded default cap: {got}")
    expect(any(item["canonical_url"] == "https://a.example/2" and item["pinned"] for item in got["items"]),
           f"pinned item dropped: {got}")
    merged_one = next(item for item in got["items"] if item["canonical_url"] == "https://a.example/1")
    expect(merged_one["timestamp_ns"] == 30, f"dedup should keep newer duplicate: {got}")

    many_visible = [
        {"canonical_url": f"https://v.example/{i}", "timestamp_ns": i, "pinned": i < 3}
        for i in range(150)
    ]
    many_pending = [
        {"canonical_url": f"https://p.example/{i}", "timestamp_ns": 1000 + i, "pinned": False}
        for i in range(150)
    ]
    capped = oracle.call({
        "op": "merge_pending",
        "visible": many_visible,
        "pending": many_pending,
        "cap": 200,
    })
    expect(capped["length"] <= 200, f"cap 200 violated: {capped}")
    expect(capped["unique"] is True, f"capped merge not unique: {capped}")
    pinned_kept = [item for item in capped["items"] if item["pinned"]]
    expect(len(pinned_kept) == 3, f"pinned items dropped under cap: {capped}")

    # Newer unpinned pending items should beat older unpinned visible items.
    old = [{"canonical_url": f"https://old.example/{i}", "timestamp_ns": i, "pinned": False} for i in range(10)]
    new = [{"canonical_url": f"https://new.example/{i}", "timestamp_ns": 100 + i, "pinned": False} for i in range(10)]
    evict = oracle.call({"op": "merge_pending", "visible": old, "pending": new, "cap": 10})
    kept = {item["canonical_url"] for item in evict["items"]}
    expect(all(f"https://new.example/{i}" in kept for i in range(10)), f"newer items lost eviction: {evict}")
    expect(all(f"https://old.example/{i}" not in kept for i in range(10)), f"older items survived eviction: {evict}")


def main() -> int:
    if not ORACLE.is_file() or not os.access(ORACLE, os.X_OK):
        print(f"missing oracle binary: {ORACLE}", file=sys.stderr)
        return 1
    oracle = Oracle(ORACLE)
    try:
        golden = check_golden(oracle)
        check_decay_properties(oracle)
        check_dismiss_properties(oracle)
        check_budget_properties(oracle)
        check_merge_properties(oracle)
    finally:
        oracle.close()
    print(f"engagement oracle tests passed ({golden} golden cases + property checks)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
