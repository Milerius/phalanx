## Conflict-aware ECS System Pipeline & Parallel-Wave Scheduler.
##
## Systems declare explicit `reads` and `writes` `ComponentMask` sets per
## execution `Stage`. The scheduler computes exact component access conflicts
## in O(1) bitmask ops and packs non-conflicting systems into deterministic
## parallel waves (ready for multi-core execution on native and deterministic
## sequential execution on WASM32).

{.feature: "staticContracts".}

import ./mask
import ./world

type
  Stage* = enum
    stPreUpdate
    stUpdate
    stPostUpdate
    stFixedUpdate

  SystemProc* = proc(w: var World; ctx: nil pointer) {.nimcall.}

  SystemEntry* = object
    name*: string
    stage*: Stage
    reads*: ComponentMask
    writes*: ComponentMask
    ctx*: nil pointer
    fn*: SystemProc

  Wave* = object
    systemIndices*: seq[int]
    combinedReads*: ComponentMask
    combinedWrites*: ComponentMask

  StagePlan* = object
    waves*: seq[Wave]

  Scheduler* = object
    systems*: seq[SystemEntry]
    plans*: array[4, StagePlan]
    dirty*: bool

func stageIndex*(s: Stage): range[0 .. 3] {.inline.} =
  case s
  of stPreUpdate: result = 0
  of stUpdate: result = 1
  of stPostUpdate: result = 2
  of stFixedUpdate: result = 3

func initScheduler*(): Scheduler =
  result = Scheduler(systems: @[], dirty: true)
  for i in 0 ..< 4:
    result.plans[i] = StagePlan(waves: @[])

func masksConflict*(readsA, writesA, readsB, writesB: ComponentMask): bool {.inline.} =
  ## True iff A and B have a write-read or write-write data hazard on any component.
  if not containsNone(writesA, writesB):
    return true
  if not containsNone(writesA, readsB):
    return true
  if not containsNone(writesB, readsA):
    return true
  result = false

func maskUnion*(a, b: ComponentMask): ComponentMask {.inline.} =
  result = ComponentMask(words: [
    a.words[0] or b.words[0],
    a.words[1] or b.words[1],
    a.words[2] or b.words[2],
    a.words[3] or b.words[3]
  ])

proc addSystem*(s: var Scheduler; name: string; stage: Stage;
                reads, writes: ComponentMask;
                fn: SystemProc; ctx: nil pointer = nil): int {.
    ensures: result >= 0.} =
  let idx = s.systems.len
  s.systems.add(SystemEntry(
    name: name,
    stage: stage,
    reads: reads,
    writes: writes,
    ctx: ctx,
    fn: fn
  ))
  s.dirty = true
  result = idx

func appendToWave(wave: var Wave; sysIdx: int;
                  reads, writes: ComponentMask) {.inline.} =
  wave.combinedReads = maskUnion(wave.combinedReads, reads)
  wave.combinedWrites = maskUnion(wave.combinedWrites, writes)
  wave.systemIndices.add(sysIdx)

func packIntoPlan(plan: var StagePlan; sysIdx: int;
                  reads, writes: ComponentMask) =
  for wIdx in 0 ..< plan.waves.len:
    let wr = plan.waves[wIdx].combinedReads
    let ww = plan.waves[wIdx].combinedWrites
    if not masksConflict(wr, ww, reads, writes):
      appendToWave(plan.waves[wIdx], sysIdx, reads, writes)
      return
  plan.waves.add(Wave(
    systemIndices: @[sysIdx],
    combinedReads: reads,
    combinedWrites: writes
  ))

func buildPlan*(s: var Scheduler) =
  ## Packs systems in each stage into deterministic conflict-free waves.
  for st in 0 ..< 4:
    s.plans[st].waves.setLen(0)

  let total = s.systems.len
  for idx in 0 ..< total:
    if idx < s.systems.len:
      let sys = s.systems[idx]
      let st = int(stageIndex(sys.stage))
      packIntoPlan(s.plans[st], idx, sys.reads, sys.writes)
  s.dirty = false

func waveCount*(s: var Scheduler; stage: Stage): int {.inline, ensures: result >= 0.} =
  if s.dirty:
    s.buildPlan()
  let st = int(stageIndex(stage))
  result = s.plans[st].waves.len

proc runWave(wave: Wave; systems: seq[SystemEntry]; w: var World) =
  for k in 0 ..< wave.systemIndices.len:
    let sysIdx = wave.systemIndices[k]
    if sysIdx >= 0 and sysIdx < systems.len:
      let fn = systems[sysIdx].fn
      let ctx = systems[sysIdx].ctx
      fn(w, ctx)

proc runStagePlan(plan: StagePlan; systems: seq[SystemEntry]; w: var World) =
  for wIdx in 0 ..< plan.waves.len:
    runWave(plan.waves[wIdx], systems, w)

proc runStage*(s: var Scheduler; w: var World; stage: Stage) =
  ## Executes all waves for `stage` in deterministic topological order.
  if s.dirty:
    s.buildPlan()
  let st = int(stageIndex(stage))
  runStagePlan(s.plans[st], s.systems, w)

proc tick*(s: var Scheduler; w: var World) =
  ## Executes a standard frame pipeline: PreUpdate -> Update -> PostUpdate.
  s.runStage(w, stPreUpdate)
  s.runStage(w, stUpdate)
  s.runStage(w, stPostUpdate)
