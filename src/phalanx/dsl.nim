## Compile-time Component & Query Metaprogramming DSL for Phalanx.
##
## Uses Nimony's first-class `concept` system (`Component`) and compile-time
## templates to bind Nim types to static `ComponentId` constants with zero
## runtime type-ID overhead, strict definition-time type checking, and full
## `staticContracts` + WASM32 compatibility.

{.feature: "staticContracts".}

import ./mask
import ./entity
import ./world
import ./query

type
  Component* = concept
    ## Any type bound via `defineComponent(MyType, N)` satisfies `Component`.
    func compId(x: Self): ComponentId

template defineComponent*(T, idVal: untyped) {.untyped.} =
  ## Binds component type `T` to compile-time `ComponentId(idVal)`.
  func compId(x: T): ComponentId {.inline, inject.} =
    ComponentId(idVal)

template register*(w, T: untyped) {.untyped.} =
  ## Registers component type `T` using its compile-time `compId`.
  registerType[T](w, compId(default(T)))

template registerTag*(w, T: untyped) {.untyped.} =
  ## Registers zero-size tag component `T`.
  registerComponent(w, compId(default(T)), 0)

proc set*[T: Component](w: var World; e: EntityId; val: T): bool {.inline.} =
  ## Adds or updates component `val` on `e` by type.
  result = setComponent(w, e, compId(val), val)

proc setBatch*[T: Component](w: var World; ents: seq[EntityId]; val: T): int {.inline.} =
  ## Bulk-adds or updates component `val` across `ents` by type.
  result = addBatch(w, ents, compId(val), val)

template has*(w, e, T: untyped): untyped {.untyped.} =
  hasComponent(w, e, compId(default(T)))

template get*(w, e, T: untyped): untyped {.untyped.} =
  getComponentPtr[T](w, e, compId(default(T)))

template del*(w, e, T: untyped): untyped {.untyped.} =
  removeComponent(w, e, compId(default(T)))

template delBatch*(w, ents, T: untyped): untyped {.untyped.} =
  removeBatch(w, ents, compId(default(T)))

proc spawnWith*[A: Component; B: Component](w: var World; a: A; b: B): EntityId {.inline.} =
  result = spawn2(w, compId(a), a, compId(b), b)

proc spawnWith*[A: Component; B: Component; C: Component](
    w: var World; a: A; b: B; c: C): EntityId {.inline.} =
  result = spawn3(w, compId(a), a, compId(b), b, compId(c), c)

proc spawnMany*[A: Component; B: Component](
    w: var World; count: int; a: A; b: B): int {.inline, requires: count >= 0.} =
  result = spawnBatch2(w, count, compId(a), a, compId(b), b)

proc spawnMany*[A: Component; B: Component; C: Component](
    w: var World; count: int; a: A; b: B; c: C): int {.inline, requires: count >= 0.} =
  result = spawnBatch3(w, count, compId(a), a, compId(b), b, compId(c), c)

template query*(A: untyped): untyped {.untyped.} =
  initQuery1(compId(default(A)))

template query*(A, B: untyped): untyped {.untyped.} =
  initQuery2(compId(default(A)), compId(default(B)))

template query*(A, B, C: untyped): untyped {.untyped.} =
  initQuery3(compId(default(A)), compId(default(B)), compId(default(C)))

template query*(A, B, C, D: untyped): untyped {.untyped.} =
  initQuery4(compId(default(A)), compId(default(B)), compId(default(C)), compId(default(D)))

template maskOf*(A: untyped): untyped {.untyped.} =
  singleMask(compId(default(A)))

template maskOf*(A, B: untyped): untyped {.untyped.} =
  withBit(singleMask(compId(default(A))), compId(default(B)))

template maskOf*(A, B, C: untyped): untyped {.untyped.} =
  withBit(withBit(singleMask(compId(default(A))), compId(default(B))), compId(default(C)))

template maskOf*(A, B, C, D: untyped): untyped {.untyped.} =
  withBit(withBit(withBit(singleMask(compId(default(A))), compId(default(B))),
                  compId(default(C))), compId(default(D)))
