# MathDraw Project Guidelines

Read the [Architecture & Development Guide](docs/dev/ARCHITECTURE.md) before making changes; treat its design boundaries and approved roadmap as authoritative. If you find an architectural inconsistency or contradiction, report the specific item, evidence, and impact before implementing changes. Do not modify architecture, add unapproved features, or deviate from the roadmap without authorization.

## Directory Responsibilities

| Path | Responsibility |
| --- | --- |
| `assets/` | 2D assets, multi-page PDFs, font fixtures, gallery figures, and animations |
| `crates/` | Four production Rust crates: geometry kernel (`mathdraw-core`), exporters (`mathdraw-export`), daemon (`mathdraw-daemon`), and standalone CAS worker (`mathdraw-cas-worker`) |
| `docs/` | Bilingual user manuals (`manual/en/`, `manual/zh-CN/`), developer docs (`dev/`), and shared figures (`assets/`) |
| `examples/` | Repository-level examples split by `plain/`, `core/`, `rust/`, `cas/` and `figure-stream/`; run from the repository root |
| `haskell/` | Pure Haskell2010 `MathDraw.Core*` / `MathDraw.Plain` library (`src/`) and test suite (`test/`) |
| `lab/` | High-level domain libraries (`MathDraw.Lab.*`), demos, CLI runner, and evidence records |
| `packaging/` | Installer, license texts, and Cabal templates |
| `review/` | Generated PDFs, SVGs, and GLBs for manual visual review |
| `scripts/` | Build, verification, hygiene, audit, packaging, and release-test scripts |
| `target/`, `dist-newstyle/`, `.build_demos_cache/` | Tool-generated build outputs and demo caches; release tarballs and checksums live in `target/dist/` |

## Engineering Hard Rules

1. Maximum control-flow nesting depth is 3.
2. Maximum function length is 100 lines; split complex logic by responsibility.
3. Code comments must be written in English.
4. Name production source files by function and responsibility. Phase numbers belong only in architecture notes, development history, Git commits, and phase demos.
5. Centralize Rust numerical tolerances and empirical thresholds in `crates/mathdraw-core/src/geometry/tolerance.rs`, organized by physical meaning and units; do not scatter unnamed `1e-*` literals in production code. Keep Haskell pure-math and shared defaults in internal `MathDraw.Core.Tolerance` (checked by the hygiene script).
6. Keep `haskell/` strictly Haskell2010 with internal implementation modules listed in Cabal `other-modules`. Any change to public primitives must update signatures, defaults, units, limits, and examples in [PRIMITIVES.md](docs/manual/en/PRIMITIVES.md) (and its Chinese counterpart).
7. Core RPC version must match identically across daemon, CLI, and Haskell client. Protocol bumps must update all three ends, release manifests, audit/verification scripts, and protocol docs in one change, verifying both current-version handshake success and old-version rejection. External CAS Protocol v2 is maintained independently; update [CAS_ADAPTER.md](docs/dev/CAS_ADAPTER.md) on contract changes.
8. `MathDraw.Core` primitives are frozen; any change requires maintainer approval.
9. Every confirmed user-reported bug fix must include a non-trivial regression test (failing before the fix, passing after) and be logged in the Regression & Performance Records table in [ARCHITECTURE.md](docs/dev/ARCHITECTURE.md#regression-and-performance-records).

## Verification Entry Points

| Scope | Command (from repository root) |
| --- | --- |
| Rust | `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets --locked -- -D warnings`, `cargo test --workspace --locked` |
| Haskell | `cabal test mathdraw-test` (use full demo runs for cross-session checks) |
| Hygiene & docs | `python3 scripts/check_hygiene.py` |
| Rendering & demos | `python3 -B scripts/verify_all.py` and `python3 -B scripts/render_demos.py` |
| Lab | `python3 -B lab/scripts/check_lab.py --smoke` / `--all` |
| Packaging & CLI | `python3 -B scripts/package_release.py`, then `python3 -B scripts/tests/test_release.py` |

Demo scripts verify outputs are refreshed, non-empty, and parseable; visual review of paint order, transparency, antialiasing, and typography stays in `review/`. See [Development & Release](docs/dev/ARCHITECTURE.md#development-and-release).
