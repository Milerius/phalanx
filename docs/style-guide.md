# Phalanx Coding & Optimization Style Guide

Derived directly from `nim-lang/nimony` (`AGENTS.md`, `src/lengc/shoggoth/vectorizer.nim`) and `mratsim/constantine` (`ARCHITECTURE.md`, `constantine/platforms/`).

## 1. Nimony Idioms & Safety Rules
- **Strict module headers:** Every core module under `src/phalanx/` starts with `{.feature: "staticContracts".}`.
- **Explicit state objects:** Thread `var w: World` / `var t: ArchetypeTable` explicitly through flat, single-purpose `func`/`proc`s. Never use closures in hot paths.
- **No hidden global state:** Core ECS never uses mutable module globals (respects Nimony's `.sync` global rule and allows multiple isolated `World` instances + clean WASM re-entrancy).
- **Non-nil pointers by default:** Only mark pointers `nil ptr T` when `nil` is an actual domain state (e.g., unallocated sparse pages or zero-capacity buffer).
- **Zero-allocation errors:** Core hot-path routines never raise `ref` exceptions; use `bool` / `int32` sentinels / `ErrorCode` or static `.requires` preconditions.
- **Polymorphic accessors & borrow safety:** Prefer `func` (`noSideEffect`) for pure queries/indexers, respect call-site aliasing exclusion (`f(x, x)` rejected when one is `var`), and avoid mutating containers during active borrows.

## 2. Constantine Performance Rules
- **Zero-dependency core:** `src/phalanx/` imports only minimal Nimony stdlib modules (no `std/tables`, no `std/strutils`, no `std/os` in core).
- **Parameter ordering:** `(ctx/world, outArg, inoutArg, inArg)` so method-call syntax (`world.spawn(...)`) reads cleanly and in-place mutation avoids large-struct copies.
- **64-byte cache-line alignment:** All SoA component columns and dense sparse-set arrays are 64-byte aligned.
- **Tight auto-vectorizable inner loops:**
  - Extract raw `ptr UncheckedArray[T]` and `let n = table.len` outside the loop.
  - Use simple counted `for i in 0 ..< n:` loops with unit stride and zero branches inside the inner body.
  - Mark tiny leaf helpers `{.inline.}` and keep cold slow-paths (table growth, new archetype creation) `{.noinline.}` so hot loops stay compact in L1i.
- **Branchless bit hacks:** Use portable hardware intrinsics (`Ctz`, `Clz`, `Popcount`), power-of-2 capacities (`cap - 1` bitmasking), and `roundStepUp` alignment arithmetic.
- **WASM32 portability:** Never assume `sizeof(int) == 8` or `sizeof(pointer) == 8`. Use `uint32` / `uint64` for all wire/storage IDs, masks, and counters.

## 3. Code Hygiene Ratchets
- Max lines per `.nim` file under `src/`: `500`
- Max lines per `func`/`proc`: `85`
- Zero em-dashes (`U+2014`) or en-dashes (`U+2013`) in code, comments, and docs.
- Every benchmark emits an integer checksum verified across all backends and competitors.
