# Sift formal verification

Lean 4 packages that model backend and on-device behavior, prove invariants, and expose JSON oracles for tests.

All packages pin `leanprover/lean4:v4.37.1` in `lean-toolchain`. Install [elan](https://github.com/leanprover/elan), then build from the package directory.

## Suites

| Path | Models | Oracle |
| --- | --- | --- |
| [`auth/`](auth/) | Sign in with Apple sessions, refresh rotation, replay revocation | `auth-oracle` |
| [`feed/`](feed/) | Feed TTL visibility and cursor pagination | `feed-oracle` |
| [`refresh/`](refresh/) | Per-user refresh cooldown | `refresh-oracle` |
| [`engagement/`](engagement/) | On-device engagement, lead scoring, fetch budgets, source scheduling | `engagement-oracle` |
| [`local_merge/`](local_merge/) | URL canonicalization and local feed merge | `local-merge-oracle` |

Shared canonicalization cases live in [`../testdata/canonical_urls.json`](../testdata/canonical_urls.json).

## Build and prove

```bash
cd formal/auth
lake build
lake build auth-oracle
```

Use the matching oracle target in the other packages: `feed-oracle`, `refresh-oracle`, `engagement-oracle`, `local-merge-oracle`.

## Oracle tests

Engagement and local merge ship self-contained Python suites:

```bash
cd formal/engagement
lake build engagement-oracle
python3 tests/run_oracle_tests.py

cd ../local_merge
lake build local-merge-oracle
python3 tests/run_oracle_tests.py
```

Auth, feed, and refresh oracles are consumed by Go differential tests in `backend/`. Point the tests at the built binaries:

```bash
export SIFT_AUTH_ORACLE="$PWD/formal/auth/.lake/build/bin/auth-oracle"
export SIFT_FEED_ORACLE="$PWD/formal/feed/.lake/build/bin/feed-oracle"
export SIFT_REFRESH_ORACLE="$PWD/formal/refresh/.lake/build/bin/refresh-oracle"
export SIFT_REQUIRE_LEAN_ORACLE=1
cd backend
go test -race ./internal/api ./internal/store -count=1
```

CI also checks that Lean sources contain no `sorry` or `axiom`. Auth, engagement, and local merge additionally reject `native_decide`.
