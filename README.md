# Phalanx

A formally verified, zero-dependency, WASM32-first Entity Component System written in **[Nimony](https://github.com/nim-lang/nimony)** (Nim 3), combining Nimony's compile-time proof engine (`staticContracts`, `std/leanspec`, borrow checking) with **[Constantine](https://github.com/mratsim/constantine)**-grade mechanical sympathy (64-byte cache-line aligned SoA storage, inline word-sized copies, branch prediction hints, zero GC overhead).

## Architecture

Phalanx uses a **Dual-Storage Hybrid Architecture**:
- **64B-Aligned SoA Archetype Tables (`src/phalanx/table.nim`, `world.nim`)**: contiguous typed component columns aligned to 64-byte cache lines, O(1) direct-indexed archetype graph edges, inline word-sized row migrations, and zero-overhead bulk spawning (`spawnMany`).
- **Paged Sparse-Set Tier (`src/phalanx/sparse.nim`)**: lazily allocated 4096-slot RAII pages with 64B-aligned dense arrays for high-churn components and zero-fragmentation tags.
- **Epoch-Cached Queries (`src/phalanx/query.nim`)**: single-compare epoch validation (`q.epoch == w.archetypeEpoch`) and inline `chunks1..4` iterators exposing 64B-aligned column pointers for Clang NEON/AVX, Nimony Native AArch64, and WASM32.
- **Metaprogramming Component DSL (`src/phalanx/dsl.nim`)**: Nimony `concept` (`Component`) + `{.untyped.}` `defineComponent` templates bind component types to static `ComponentId` constants at compile time.
- **Conflict-Aware System Scheduler (`src/phalanx/scheduler.nim`)**: 256-bit `ComponentMask` hazard analysis packs disjoint systems per stage (`PreUpdate`, `Update`, `PostUpdate`, `FixedUpdate`) into deterministic conflict-free waves.
- **Hybrid Communication (`src/phalanx/events.nim`)**:
  - `EventChannel[E]` + register-cached `EventWriter[E]` + multi-reader `EventCursor` (Bevy-style double-buffered 64B-aligned queues).
  - `SignalBus[E]` (EnTT/Flecs-style zero-allocation synchronous observer slots).
- **WASM32 First-Class (`nimony w`)**: compiles directly to a **31.5 KiB** standalone `.wasm` binary with zero external WASM toolchain (no Emscripten, no `wasm-ld`).

## Head-to-Head Benchmarks (Apple Silicon ARM64)

Measured with `just bench` (`benchmarks/run_benchmarks.py`, best of 5 runs, all checksums verified bit-identical across every engine and backend):

| Benchmark | Phalanx-C (`clang -O3 -mcpu=native`) | Phalanx-Native (`nimony n`, no C) | EnTT v3.14.0 (`clang++ -O3`) | Flecs v4.0.4 (`clang -O3`) | `bevy_ecs` 0.15 (`cargo --release`) |
|---|---:|---:|---:|---:|---:|
| `spawn_batch_100k` | **0.233 ms** | 1.032 ms | 1.540 ms | 0.958 ms | 1.029 ms |
| `iter2_100k_x50` | **2.626 ms** | 9.220 ms | 11.091 ms | 2.871 ms | 5.886 ms |
| `iter3_100k_x50` | 4.392 ms | 12.733 ms | 10.364 ms | **3.901 ms** | 8.970 ms |
| `iter_frag16_100k_x50` | 3.556 ms | 8.974 ms | 15.983 ms | **2.907 ms** | 7.035 ms |
| `churn_sparse_50k` | **0.372 ms** | 0.570 ms | 1.370 ms | 2.679 ms | 1.974 ms |
| `add_remove_table_20k` | 0.713 ms | 1.384 ms | **0.430 ms** | 1.368 ms | 1.976 ms |
| `events_100k_x10` | 3.076 ms | **2.040 ms** | 6.228 ms | 38.110 ms | 2.127 ms |

**WASM32 (`nimony w`, Node V8 JIT, 32,233 B binary):**
- `iter2_100k_x50`: **7.911 ms** (faster than native C++ EnTT at 11.091 ms, identical checksum `32400000`).

## Quickstart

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
discard w.spawnMany(100_000, Pos(x: 1, y: 2, z: 3), Vel(vx: 0.25, vy: 0.5, vz: 0.75))

var q = query(Pos, Vel)
for ch in chunks2[Pos, Vel](w, q):
  let p = ch.a
  let v = ch.b
  for i in 0 ..< ch.len:
    p[i].x = p[i].x + v[i].vx
    p[i].y = p[i].y + v[i].vy
    p[i].z = p[i].z + v[i].vz
```

## Verification & Zero-Bug Guardrails

Run every gate with one command:

```bash
just check
```

What `just check` enforces:
1. **`{.feature: "staticContracts".}`** across every core module under `src/phalanx/` (zero `{.assume.}` pragmas) plus negative compile-fail tests (`tests/tcontracts_neg/tbad_oob.nim`).
2. **Multi-backend parity**: unit tests (`tcore`), DSL/scheduler/events tests (`tsystems_events`), and a **50,000-op deterministic simulation oracle** (`tsim_fuzz`) verified across C/Clang, Native AArch64 (`nimony n`), and WASM32 (`nimony w` + Node).
3. **Machine-checked Lean 4 proofs** (`proofs/lean/PhalanxProofs.lean`, 8 theorems, 0 `sorry`) bound 1:1 to executable `std/leanspec` predicates (`src/phalanx/specs.nim`).
4. **TLA+ protocol models** (`proofs/tla/entity_lifecycle.tla`, `archetype_migration.tla`) with explicit break-the-fix bug-injection hooks.
5. **100.00% deduplicated function coverage** (`scripts/coverage.py` via Clang LLVM source-based coverage).
6. **Repository ratchets** (`ratchets.toml` + `scripts/ratchets.py`): file/proc line caps, zero forbidden dashes, WASM binary size ceiling (`<= 64 KiB`), and `proofs/formal-manifest.toml` hash drift checks.

Run head-to-head benchmarks:

```bash
just bench
```

## Documentation

- [Architecture & Design Specification](docs/design.md)
- [Nimony + Constantine Style Guide](docs/style-guide.md)
