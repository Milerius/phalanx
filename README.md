<p align="center">
  <img src="docs/assets/phalanx-banner.png" alt="Phalanx - Formally Verified, WASM-First SoA ECS in Nimony" width="100%" />
</p>

<p align="center">
  <a href="https://github.com/Milerius/phalanx/actions/workflows/ci.yml">
    <img src="https://github.com/Milerius/phalanx/actions/workflows/ci.yml/badge.svg" alt="CI" />
  </a>
  <a href="LICENSE">
    <img src="https://img.shields.io/badge/license-MIT%20%2F%20Apache--2.0-blue.svg" alt="License: MIT / Apache-2.0" />
  </a>
  <img src="https://img.shields.io/badge/language-Nimony%20(Nim%203)-f5c542.svg" alt="Language: Nimony (Nim 3)" />
  <img src="https://img.shields.io/badge/WASM32-30.4%20KiB%20zero--toolchain-38bdf8.svg" alt="WASM32: 30.4 KiB" />
  <img src="https://img.shields.io/badge/coverage-100%25%20functions-22c55e.svg" alt="Coverage: 100%" />
  <img src="https://img.shields.io/badge/proofs-Lean%204%20%2B%20TLA%2B%20%2B%20staticContracts-a855f7.svg" alt="Formally Verified" />
</p>

<p align="center">
  <b>A formally verified, zero-dependency, WASM32-first Entity Component System written in <a href="https://github.com/nim-lang/nimony">Nimony</a> (Nim 3).</b><br/>
  Combining compile-time static contract proofs, machine-checked Lean 4 &amp; TLA+ models, and <a href="https://github.com/mratsim/constantine">Constantine</a>-grade mechanical sympathy.
</p>

---

## Why Phalanx?

Most ECS libraries force a trade-off between **archetype iteration speed** (Flecs, `bevy_ecs`), **sparse-set structural churn** (EnTT), **WASM binary footprint**, and **memory-safety / formal verification**. Phalanx refuses that trade-off:

- **Dual-Storage Hybrid Engine:** 64-byte cache-line aligned Structure-of-Arrays (SoA) **Archetype Tables** with O(1) precomputed `MovePlan` edge transitions, paired with a lazily paged **Sparse-Set Tier** (4096-slot RAII pages) for high-churn components and zero-fragmentation tags.
- **Zero-Overhead Queries & SIMD Streaming:** Single-compare epoch validation (`q.epoch == w.archetypeEpoch`) and inline `chunks1..4` iterators yielding 64B-aligned pointers for Clang NEON/AVX, Nimony's native AArch64/x64 backend (`nimony n`), and WASM32 (`nimony w`).
- **Metaprogramming Component DSL:** Nimony `concept` (`Component`) + `{.untyped.}` `defineComponent` templates bind types to static `ComponentId` constants at compile time with zero RTTI and zero runtime hashing.
- **Best-of-Breed Communication:** Combines Bevy-style double-buffered 64B-aligned **`EventChannel[E]`** (with register-resident `EventWriter[E]` + multi-reader `EventCursor`) and EnTT/Flecs-style zero-allocation synchronous **`SignalBus[E]`**.
- **Deterministic Conflict-Aware Scheduler:** 256-bit `ComponentMask` read/write hazard analysis packs disjoint systems across 4 stages (`PreUpdate`, `Update`, `PostUpdate`, `FixedUpdate`) into deterministic conflict-free waves.
- **WASM32 First-Class (`30.4 KiB`):** Compiles straight to a standalone `.wasm` module with `nimony w` (no Emscripten, no `wasm-ld`, zero host imports, zero mutable globals).
- **Formally Verified from Day 1:** `{.feature: "staticContracts".}` across every core module (zero `{.assume.}`), 8 machine-checked **Lean 4** theorems (0 `sorry`), **TLC-verified TLA+ protocol models** with automated break-the-fix counterexamples, a **50,000-op deterministic simulation oracle**, and **100.00% function coverage**.

---

## Head-to-Head Benchmarks

Measured on Apple Silicon (ARM64) with `just bench` ([run_benchmarks.py](benchmarks/run_benchmarks.py), best of 5 runs). **Every engine, language port, and backend is verified against bit-identical integer checksums** so no dead-code elimination or semantic drift can skew results.

### Phalanx (Nimony) vs EnTT, Flecs, and `bevy_ecs`

| Benchmark | Phalanx-C (`clang -O3`) | Phalanx-Native (`nimony n`, no C) | EnTT v3.14.0 (`clang++ -O3`) | Flecs v4.0.4 (`clang -O3`) | `bevy_ecs` 0.15 (`cargo --release`) | Phalanx-C vs Best |
|---|---:|---:|---:|---:|---:|---:|
| `spawn_batch_100k` | **0.173 ms** | 0.397 ms | 1.587 ms | 0.941 ms | 1.208 ms | **5.44x FASTER** |
| `iter2_100k_x50` | **2.843 ms** | 5.645 ms | 7.202 ms | 2.865 ms | 6.946 ms | **1.01x FASTER** |
| `iter3_100k_x50` | 3.897 ms | 6.852 ms | 6.336 ms | **3.864 ms** | 9.104 ms | 0.99x (0.033 ms) |
| `iter_frag16_100k_x50` | 2.911 ms | 5.457 ms | 10.044 ms | **2.883 ms** | 6.973 ms | 0.99x (0.028 ms) |
| `churn_sparse_50k` | **0.183 ms** | 0.433 ms | 0.883 ms | 2.663 ms | 2.021 ms | **4.83x FASTER** |
| `add_remove_table_20k` | 0.410 ms | 0.832 ms | **0.274 ms** | 1.363 ms | 1.997 ms | 3.32x faster than Flecs |
| `events_100k_x10` | **0.640 ms** | 1.520 ms | 6.194 ms | 37.984 ms | 1.675 ms | **2.62x FASTER** |

### 1:1 Multi-Language Phalanx Ports (Same Dual-Storage Hybrid ECS + Native Formal Proofs)

To compare modern systems languages and compilers apples-to-apples on the exact same Dual-Storage Hybrid ECS architecture (generational `EntityDir`, 256-bit `ComponentMask`, SoA `ArchetypeTable` + cached `MovePlan`, lazily paged 4096-slot `SparsePool`, epoch `QueryPlan`, double-buffered `EventChannel` + `EventCursor`), Phalanx includes 1:1 implementations under [`ports/`](ports/) in **Pure non-OOP C++26** (compiled with both [FTLC](https://github.com/rysana-os/ftlc) and Clang++), **Zig**, **Blood**, and **CleverLang**, each verified with its own native proof/contract tooling (`just verify-ports`). *(Note: Rattle was omitted because it targets x86-64 Linux only and does not run on macOS ARM64.)*

| Benchmark | Nimony-C | Nimony-Nat | C++26-Clang | C++26-FTLC | Zig 0.17 | Blood 0.0.25 | Clever-C | Clever-LLVM |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `spawn_batch_100k` | 0.173 ms | 0.397 ms | **0.136 ms** | 0.522 ms | 0.297 ms | 0.171 ms | 1.396 ms | 1.227 ms |
| `iter2_100k_x50` | 2.843 ms | 5.645 ms | 2.826 ms | 4.400 ms | 3.850 ms | **2.663 ms** | 9.037 ms | 6.982 ms |
| `iter3_100k_x50` | 3.897 ms | 6.852 ms | **3.807 ms** | 5.461 ms | 5.058 ms | 4.113 ms | 13.466 ms | 11.313 ms |
| `iter_frag16_100k_x50` | 2.911 ms | 5.457 ms | 2.884 ms | 4.406 ms | 3.887 ms | **2.703 ms** | 7.208 ms | 7.035 ms |
| `churn_sparse_50k` | 0.183 ms | 0.433 ms | 0.252 ms | 0.206 ms | **0.151 ms** | 0.277 ms | 0.420 ms | 0.510 ms |
| `add_remove_table_20k` | 0.410 ms | 0.832 ms | **0.358 ms** | 0.396 ms | 0.485 ms | 0.433 ms | 1.270 ms | 1.196 ms |
| `events_100k_x10` | 0.640 ms | 1.520 ms | 0.652 ms | 0.928 ms | 0.873 ms | **0.636 ms** | 1.332 ms | 2.618 ms |

Key takeaways:
- **Nimony-C** hits `0.173 ms` on `spawn_batch_100k` (5.44x faster than Flecs, 7.0x faster than Bevy, 9.2x faster than EnTT), `0.183 ms` on `churn_sparse_50k` (4.83x faster than EnTT, 11.0x faster than Bevy, 14.5x faster than Flecs, faster than C++26-Clang, FTLC, and Blood), `0.410 ms` on `add_remove_table_20k`, and `0.640 ms` on `events_100k_x10`; **Nimony-Native (`nimony n`)** drops to `0.397 ms` on `spawn_batch_100k` and beats Rust `bevy_ecs` on 7/7 benchmarks without any C compiler or LLVM; **Phalanx-WASM32** (`31,118 B` = **30.4 KiB**) runs `iter2_100k_x50` in **6.898 ms** in Node V8 (faster than native Rust `bevy_ecs` and native C++20 EnTT!).
- **Blood 0.0.25** (`--opt 3 --lto thin`, `view_of_mut` hoisted slices, 100% BIR loop-proved bounds) takes **#1 overall** on `iter2_100k_x50` (`2.663 ms`), `iter_frag16_100k_x50` (`2.703 ms`), and `events_100k_x10` (`0.636 ms`), and `0.171 ms` on `spawn_batch_100k` with zero unsafe code, zero lifetimes, and `pkg/verify` exhaustive BFS model checking + break-the-fix mutation gates.
- **Pure non-OOP C++26 (Clang++)** leads `spawn_batch_100k` (`0.136 ms`), `iter3_100k_x50` (`3.807 ms`), and archetype `add_remove_table_20k` (`0.358 ms`); **FTLC 0.4.27** (`a64-macos` experimental) beats Clang++ on `churn_sparse_50k` (`0.206 ms`) and enforces C++26 P2900 `pre`/`post`/`contract_assert` contracts + `--diff-opt` (`-O0` vs `-O3`).
- **Zig 0.17.1** takes **#1 overall** on `churn_sparse_50k` (`0.151 ms`, 5.8x faster than EnTT and 17.6x faster than Flecs) with `comptime` proofs and Debug/ReleaseSafe verification.
- **CleverLang 0.4.3** proves **49/49 formal laws** (`clever prove`: 17 LRAT-checked BV/Data kernel laws + 32 Lean 4 proofs) and passes **119/119** `clever test` laws while beating `bevy_ecs` on spawn, sparse churn, table add/remove, and events.

---

## Architecture at a Glance

```text
                       +-------------------------------------------+
                       |           Phalanx World (no globals)      |
                       +-------------------------------------------+
                                |                   |             |
          +---------------------+                   |             +----------------------+
          v                                         v                                    v
+--------------------+                   +---------------------+              +---------------------+
|   EntityDir (16B)  |                   |   ArchetypeTables   |              |   SparsePool[T]     |
| 64-bit gen handles | -- (tid, row) --> | 64B-aligned SoA     |              | Lazy 4096-slot RAII |
| O(1) freelist ABA  |                   | Cached MovePlan O(1)|              | pages + 64B dense   |
+--------------------+                   +---------------------+              +---------------------+
                                                    |
                         +--------------------------+--------------------------+
                         v                                                     v
              +---------------------+                               +---------------------+
              |  Epoch QueryPlan    |                               | Hybrid Comm Layer   |
              | chunks1..4 (64B SoA)|                               | EventChannel[E]     |
              | Conflict Scheduler  |                               | SignalBus[E] (sync) |
              +---------------------+                               +---------------------+
```

---

## Quickstart

### 1. Components, Bulk Spawn & SoA Chunk Iteration

```nim
import phalanx

type
  Pos = object
    x*, y*, z*: float32
  Vel = object
    vx*, vy*, vz*: float32

defineComponent(Pos, 0)
defineComponent(Vel, 1)

var w = initWorld()
w.register(Pos)
w.register(Vel)

# Single-allocation bulk spawn straight into archetype {Pos, Vel}
discard w.spawnMany(100_000,
  Pos(x: 1, y: 2, z: 3),
  Vel(vx: 0.25, vy: 0.5, vz: 0.75))

# Auto-vectorizable 64B-aligned SoA chunk loop
var q = query(Pos, Vel)
for ch in chunks2[Pos, Vel](w, q):
  let p = ch.a
  let v = ch.b
  for i in 0 ..< ch.len:
    p[i].x = p[i].x + v[i].vx
    p[i].y = p[i].y + v[i].vy
    p[i].z = p[i].z + v[i].vz
```

### 2. Double-Buffered Events, Synchronous Signals & Conflict-Free Scheduler

```nim
import phalanx

type
  DamageEvent = object
    target*: EntityId
    amount*: int32

# High-throughput double-buffered EventChannel (Bevy-style, register-cached writer)
var ch = initEventChannel[DamageEvent]()
var cur = initEventCursor()

var wr = ch.writer()
for i in 0 ..< 10_000:
  wr.emit(DamageEvent(target: NullEntity, amount: int32(i and 15)))
wr.commit()

for ev in drainUnread(ch, cur):
  discard ev.amount
ch.swap() # O(1) epoch flip, retains 64B-aligned capacity

# Zero-allocation synchronous SignalBus (EnTT / Flecs-style observers)
proc onDamage(ctx: nil pointer; ev: DamageEvent) {.nimcall.} =
  discard ev.amount

var bus = initSignalBus[DamageEvent]()
let h = bus.connect(onDamage)
bus.emit(DamageEvent(target: NullEntity, amount: 42))
discard bus.disconnect(h)
```

### 3. Zero-Toolchain WASM32 Build

```bash
nimony w tests/twasm_smoke.nim
node benchmarks/wasm_runner.mjs nimcache/w/twaxmt29q/twasm_smoke.wasm smoke
# phalanx wasm smoke: PASS (size=31746 B, checksum=84000)
```

---

## Formal Verification & Zero-Bug Guardrails

Every change is gated by a single command:

```bash
just check
```

| Layer | Tool / Artifact | What It Proves |
|---|---|---|
| **Static Contracts** | `{.feature: "staticContracts".}` + [tbad_oob.nim](tests/tcontracts_neg/tbad_oob.nim) | Compile-time bounds, range, divisor, and loop-invariant proofs across all `src/phalanx/*.nim` (0 `{.assume.}` pragmas), plus negative compile-fail regression check. |
| **Machine-Checked Proofs** | [PhalanxProofs.lean](proofs/lean/PhalanxProofs.lean) + [specs.nim](src/phalanx/specs.nim) | 8 Lean 4 theorems (0 `sorry`) covering ABA generation safety, bitmask lattice laws, sparse-page bijection, swap-remove length reduction, and scheduler conflict symmetry. |
| **Model Checking (TLA+)** | [entity_lifecycle.tla](proofs/tla/entity_lifecycle.tla), [archetype_migration.tla](proofs/tla/archetype_migration.tla), [run_tla.py](scripts/run_tla.py) | Exhaustive TLC state-space verification + automated `InjectBug` break-the-fix runs proving `NoStaleHandleReuse` and `BijectionInvariant` catch injected faults loudly. |
| **Deterministic Simulation** | [tsim_fuzz.nim](tests/tsim_fuzz.nim) | 50,000-op deterministic fuzzing oracle cross-checking every live entity, component value, and sparse slot against a reference model. |
| **Multi-Backend Parity** | `nimony c`, `nimony n`, `nimony w` | Unit, DSL, scheduler, events, and WASM smoke suites verified across C/Clang, Native AArch64/x64, and WASM32. |
| **100% Coverage** | [coverage.py](scripts/coverage.py) | LLVM source-based coverage enforcing **100.00%** deduplicated Phalanx function coverage (`110/110`). |
| **Repo Ratchets** | [ratchets.toml](ratchets.toml) + [ratchets.py](scripts/ratchets.py) | File (`<= 500` LOC) and proc (`<= 85` LOC) caps, WASM size ceiling (`<= 64 KiB`), and SHA-256 drift detection via [formal-manifest.toml](proofs/formal-manifest.toml). |
| **Multi-Language Port Proofs** | `just verify-ports` ([ports/](ports/)) | Zig `comptime` + Debug/ReleaseSafe suites; FTLC C++26 P2900 `pre`/`post`/`contract_assert` + UBSan + `--diff-opt`; Blood `pkg/verify` (`verify.explore` + `verify.breaks` mutation gate + `verify.property`); CleverLang `clever prove` (49/49 BV + Data + Lean 4 laws) + `clever test` (119/119). |

Run head-to-head benchmarks across all Phalanx ports, EnTT, Flecs, and `bevy_ecs`:

```bash
just verify-ports
just bench
```

---

## Documentation

- [Architecture & Design Specification](docs/design.md)
- [Nimony + Constantine Style Guide](docs/style-guide.md)
- [Formal Verification Drift Manifest](proofs/formal-manifest.toml)

## License

Dual-licensed under **MIT** or **Apache-2.0** at your option. See [LICENSE](LICENSE).
