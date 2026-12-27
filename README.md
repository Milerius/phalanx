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
  <img src="https://img.shields.io/badge/WASM32-31.0%20KiB%20zero--toolchain-38bdf8.svg" alt="WASM32: 31.0 KiB" />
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
- **WASM32 First-Class (`31.0 KiB`):** Compiles straight to a standalone `.wasm` module with `nimony w` (no Emscripten, no `wasm-ld`, zero host imports, zero mutable globals).
- **Formally Verified from Day 1:** `{.feature: "staticContracts".}` across every core module (zero `{.assume.}`), 8 machine-checked **Lean 4** theorems (0 `sorry`), **TLC-verified TLA+ protocol models** with automated break-the-fix counterexamples, a **50,000-op deterministic simulation oracle**, and **100.00% function coverage**.

---

## Head-to-Head Benchmarks

Measured on Apple Silicon (ARM64) with `just bench` ([run_benchmarks.py](benchmarks/run_benchmarks.py), best of 5 runs). **Every engine and backend is verified against bit-identical integer checksums** so no dead-code elimination or semantic drift can skew results.

| Benchmark | Phalanx-C (`clang -O3`) | Phalanx-Native (`nimony n`, no C) | EnTT v3.14.0 (`clang++ -O3`) | Flecs v4.0.4 (`clang -O3`) | `bevy_ecs` 0.15 (`cargo --release`) | Phalanx-C vs Best |
|---|---:|---:|---:|---:|---:|---:|
| `spawn_batch_100k` | **0.273 ms** | 0.899 ms | 1.499 ms | 0.956 ms | 1.267 ms | **3.51x FASTER** |
| `iter2_100k_x50` | **2.827 ms** | 5.548 ms | 7.381 ms | 2.895 ms | 6.952 ms | **1.02x FASTER** |
| `iter3_100k_x50` | **3.924 ms** | 6.965 ms | 6.573 ms | 3.993 ms | 9.142 ms | **1.02x FASTER** |
| `iter_frag16_100k_x50` | 2.947 ms | 5.660 ms | 9.950 ms | **2.944 ms** | 7.032 ms | 1.00x (0.003 ms) |
| `churn_sparse_50k` | **0.358 ms** | 0.435 ms | 0.898 ms | 2.681 ms | 1.952 ms | **2.51x FASTER** |
| `add_remove_table_20k` | 0.425 ms | 0.824 ms | **0.276 ms** | 1.370 ms | 1.974 ms | 3.22x faster than Flecs |
| `events_100k_x10` | **0.643 ms** | 1.519 ms | 6.013 ms | 37.738 ms | 1.669 ms | **2.60x FASTER** |

Key takeaways:
- **Phalanx-C** takes **#1 overall on 5 of 7 benchmarks** (`spawn_batch_100k` 3.51x faster, `events_100k_x10` 2.60x faster, `churn_sparse_50k` 2.51x faster, `iter2_100k_x50`, and `iter3_100k_x50`), ties Flecs within 0.1% on `iter_frag16_100k_x50`, and beats archetype peers Flecs (**3.22x**) and `bevy_ecs` (**4.64x**) on `add_remove_table_20k`.
- **Phalanx-Native (`nimony n`, zero C compiler / zero LLVM)** beats Rust `bevy_ecs` (`-C target-cpu=native`) on **all 7 of 7 benchmarks**.
- **Phalanx-WASM32 (`nimony w`, Node V8 JIT)** runs `iter2_100k_x50` in **7.914 ms** (checksum `32400000`) from a **31,746 B (31.0 KiB)** standalone binary.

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

Run head-to-head benchmarks against EnTT, Flecs, and `bevy_ecs`:

```bash
just bench
```

---

## Documentation

- [Architecture & Design Specification](docs/design.md)
- [Nimony + Constantine Style Guide](docs/style-guide.md)
- [Formal Verification Drift Manifest](proofs/formal-manifest.toml)

## License

Dual-licensed under **MIT** or **Apache-2.0** at your option. See [LICENSE](LICENSE).
