# Phalanx Architecture & Design Specification

## 1. Goal & Non-Negotiable Principles

**Phalanx** is a formally verified, zero-dependency, WASM32-first Entity Component System written in **Nimony** (Nim 3), engineered to beat **EnTT**, **Flecs**, and **`bevy_ecs`** across standard ECS benchmarks while holding strict zero-bug guardrails.

Core engineering laws:
1. **Prove before trusting:** Core modules compile with `{.feature: "staticContracts".}` so index bounds, capacities, and invariants are mathematically discharged at compile time with zero runtime check overhead.
2. **Mechanical sympathy (Constantine discipline):** 64-byte cache-line aligned SoA columns, zero GC / zero hidden allocations in hot loops, in-place mutation (`var`/`out`), branchless hardware bit-ops (`Ctz`, `Clz`, `Popcount`), `__restrict__` / `assume_aligned(64)` / prefetch hints.
3. **WASM32 first-class:** Core modules depend on zero POSIX/libc/thread primitives, never assume `sizeof(int) == 8`, and compile cleanly with `nimony w` (zero external WASM toolchain) alongside `nimony c --opt:speed` (Clang) and `nimony n --opt:speed` (native AArch64/x86_64).
4. **Benchmark truth:** Every benchmark prints a deterministic integer checksum verified across Phalanx (native + WASM), EnTT, Flecs, and `bevy_ecs`.

---

## 2. Approaches Considered

| Approach | Strengths | Weaknesses | Verdict |
|---|---|---|---|
| **A. Dual-Storage Hybrid (64B SoA Archetypes + Paged Sparse-Set Tier + O(1) Edge Graph)** | Wins dense multi-component scans (SoA SIMD) AND high-churn add/remove + tags (O(1) sparse pages with zero archetype fragmentation). | Higher state-machine complexity; requires formal TLA+/Lean proofs of transitions and bijections. | **Selected** |
| **B. Pure Archetype SoA** | Simple table layout, fast dense scans. | Loses to EnTT on single-component high-churn add/remove and tag toggling. | Rejected |
| **C. Pure Paged Sparse-Set + Owning Groups** | Fast O(1) add/remove, simple invariants. | Loses to Flecs and `bevy_ecs` on arbitrary ungrouped multi-component queries. | Rejected |

---

## 3. Core Data Structures & Memory Layout

### 3.1 Generational Entity Handles (`src/phalanx/entity.nim`)
- `EntityId = distinct uint64` (native single-register on 64-bit and native `i64` on WASM32).
  - Lower 32 bits: `slot: uint32` (index into entity directory).
  - Upper 32 bits: `gen: uint32` (generation counter; `0` is reserved for `NullEntity`, starting live generations at `1`, wrapping past `0` to `1`).
- `EntityRecord` (16 bytes, power-of-2 for shift indexing, 4 records per 64B cache line):
  - `tableId: uint32` (`InvalidTable` when dead or empty-archetype)
  - `row: uint32` (dense row index inside `tableId`)
  - `gen: uint32` (current slot generation)
  - `nextFree: uint32` (intrusive O(1) freelist link when slot is dead)

### 3.2 Fixed-Width Component Bitmask (`src/phalanx/mask.nim`)
- `MaxComponents = 256` (`4 x uint64` = 32 bytes, fits in half a cache line).
- `ComponentId = range[0 .. 255]` (checked statically by Nimony's contracts engine).
- Exact lattice operations: `withBit`, `withoutBit`, `containsAll`, `containsNone`, `hasBit`, `firstSetBit` (via Nimony's portable `Ctz` intrinsic), `popcount` (via `Popcount` intrinsic).
- Zero heap allocation; exact O(1) equality and FNV-1a / Wyhash 64-bit hash for archetype lookup.

### 3.3 64-Byte Aligned Memory & Views (`src/phalanx/memory.nim`)
- Portable 64-byte aligned buffer (`AlignedBuf[T]`): allocates `cap * sizeof(T) + 64 + sizeof(uint)` via Nimony's native allocator (works identically on Clang C, native AArch64, and WASM32 linear memory!), aligns data pointer to 64 bytes, stores raw base pointer immediately preceding the aligned address.
- Explicit lifecycle hooks (`=destroy`, `=wasMoved`, move-only `=copy` error) to guarantee zero accidental copies and zero leaks.
- Typed `View[T]` and `MutableView[T]` zero-cost slices for auto-vectorizable tight loops.

### 3.4 64B-Aligned SoA Archetype Tables (`src/phalanx/table.nim`)
- Each `ArchetypeTable` owns:
  - `mask: ComponentMask`
  - `entities: AlignedBuf[EntityId]` (parallel dense entity array, length `len`)
  - `columns: seq[Column]` (each column stores 64B-aligned raw byte buffer, `elemSize`, `elemAlign`, `compId`, plus fixed lookup array `colOfComp: array[MaxComponents, int16]` for O(1) column index resolution with `-1` sentinel!)
  - `addEdges: array[MaxComponents, int32]` and `removeEdges: array[MaxComponents, int32]` (O(1) cached archetype transition graph edges; `-1` = uncached).
- **Swap-remove relocation invariant:** Removing row `r < len` moves `entities[len - 1]` and each column's `len - 1` element into slot `r`, decrements `len`, and updates `world.records[movedEntity.slot].row = r`. Zero fragmentation, O(1) cost.
- **Direct batch spawn (`spawnBatch`):** Grows target table capacity ONCE for `N` entities, writes `N` entity records and component slices sequentially with zero edge hops.

### 3.5 Paged Sparse-Set Tier (`src/phalanx/sparse.nim`)
- For high-churn components and zero-fragmentation tags:
  - `PageShift = 12` (`PageSize = 4096` slots per page; `pageIdx = slot shr 12`, `pageOff = slot and 4095`).
  - `pages: seq[nil ptr SparsePage]` (allocated lazily on first write to that 4096-entity page).
  - `denseEntities: AlignedBuf[EntityId]` and `denseValues: AlignedBuf[T]` (64B-aligned contiguous arrays).
  - `add`, `remove`, `has`, `get` are strictly O(1), touch zero archetype tables, and iterate `denseValues` at linear memory bandwidth.
  - `SparseTagSet`: zero-value bitset + dense entity array for 1-bit tags (`Selected`, `Dirty`, `Active`).

### 3.6 Cached Epoch-Validated Queries & Parallel Dispatch (`src/phalanx/query.nim`)
- `QueryCache` caches matching `TableId`s and pre-resolved column indices, validated by a single integer comparison `q.epoch == w.archetypeEpoch`.
- Zero-overhead typed templates (`each1`, `each2`, `each3`, `each4`, `eachChunk`, `parEach2`, `parEach3`) emit flat `for i in 0 ..< n:` counted loops directly over 64B-aligned `ptr UncheckedArray[T]` columns so both Clang (C backend) and Shoggoth (AArch64 native backend) auto-vectorize into NEON/AVX instructions.
- On native builds, `parEach*` dispatches table chunks across `std/parfor` (`workload = CpuBound`); on `wasm32`, compiles cleanly to sequential chunk loops.

---

## 4. Verification & Guardrail Architecture

1. **Compile-time static contracts:** `{.feature: "staticContracts".}` across `src/phalanx/**`.
2. **Lean 4 formal proofs (`proofs/lean/`):** Verified with `lean` against executable spec functions (`std/leanspec`).
3. **TLA+ protocol models (`proofs/tla/`):** Entity lifecycle + archetype migration state machines with break-the-fix bug injections.
4. **Deterministic simulation oracle (`tests/tsim_fuzz.nim`):** 100,000+ randomized ops checked step-by-step against a simple reference model.
5. **100% coverage gate (`just cov`):** Clang source-based LLVM coverage (`xcrun llvm-profdata` + `xcrun llvm-cov`).
6. **WASM32 build & execution gate (`just wasm`):** Compiles with `nimony w`, checks binary size ceiling, runs tests & benchmarks in Node.
7. **Head-to-head benchmark suite (`just bench`):** Compiles and runs identical workloads with verified checksums across **Phalanx (C + Native + WASM)**, **EnTT**, **Flecs**, and **`bevy_ecs`**.
8. **Ratchets (`just check`):** File size, proc size, zero forbidden dashes, manifest drift, and zero un-audited `assume` pragmas.
