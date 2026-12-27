## Multi-threaded Phalanx benchmark suite using Nimony's native `std/parfor`.
## Prints CSV rows: `bench_name,best_ns,checksum` with exact parity across
## Nimony, C++26 (Clang/FTLC), Zig, Blood, CleverLang, Flecs, EnTT, and bevy_ecs.

import std/[syncio, monotimes, parfor]
import phalanx

type
  Pos = object
    x*, y*, z*, pad*: float32
  Vel = object
    vx*, vy*, vz*, pad*: float32
  Health = object
    hp*, maxHp*: int32
  Tag0 = object
    d*: uint8
  Tag1 = object
    d*: uint8
  Tag2 = object
    d*: uint8
  Tag3 = object
    d*: uint8

defineComponent(Pos, 0)
defineComponent(Vel, 1)
defineComponent(Health, 2)
defineComponent(Tag0, 4)
defineComponent(Tag1, 5)
defineComponent(Tag2, 6)
defineComponent(Tag3, 7)

const
  Reps = 5
  ParChunks = 64

proc stepRangeIter2(p: ptr UncheckedArray[Pos]; v: ptr UncheckedArray[Vel]; lo, hi: int) {.inline.} =
  for i in lo ..< hi:
    p[i].x = p[i].x + v[i].vx
    p[i].y = p[i].y + v[i].vy
    p[i].z = p[i].z + v[i].vz

proc stepRangeCompute64(p: ptr UncheckedArray[Pos]; v: ptr UncheckedArray[Vel];
                        h: ptr UncheckedArray[Health]; lo, hi: int) {.inline.} =
  for i in lo ..< hi:
    p[i].x = p[i].x + v[i].vx
    p[i].y = p[i].y + v[i].vy
    p[i].z = p[i].z + v[i].vz
    var s = cast[uint32](h[i].hp)
    for k in 0 ..< 64:
      s = (s * 1664525'u32 + 1013904223'u32) xor (s shr 13'u32)
    h[i].hp = cast[int32](s and 0x00FF_FFFF'u32)

proc stepRangeCompute16(p: ptr UncheckedArray[Pos]; v: ptr UncheckedArray[Vel];
                        h: ptr UncheckedArray[Health]; lo, hi: int) {.inline.} =
  for i in lo ..< hi:
    p[i].x = p[i].x + v[i].vx
    p[i].y = p[i].y + v[i].vy
    p[i].z = p[i].z + v[i].vz
    var s = cast[uint32](h[i].hp)
    for k in 0 ..< 16:
      s = (s * 1664525'u32 + 1013904223'u32) xor (s shr 13'u32)
    h[i].hp = cast[int32](s and 0x00FF_FFFF'u32)

proc benchParIter2(serial: bool): tuple[ns: int64, chk: int64] =
  var best = high(int64)
  var chk: int64 = 0
  for r in 0 ..< Reps:
    var w = initWorld()
    w.register(Pos)
    w.register(Vel)
    discard w.spawnMany(1_000_000,
      Pos(x: 1.0'f32, y: 2.0'f32, z: 3.0'f32, pad: 0.0'f32),
      Vel(vx: 0.25'f32, vy: 0.5'f32, vz: 0.75'f32, pad: 0.0'f32))
    var q = query(Pos, Vel)
    q.sync(w)
    let t0 = getMonoTime().ticks
    for tick in 0 ..< 20:
      for ch in chunks2[Pos, Vel](w, q):
        let p = ch.a
        let v = ch.b
        let n = ch.len
        if serial:
          stepRangeIter2(p, v, 0, n)
        else:
          let step = (n + ParChunks - 1) div ParChunks
          for c in `||<`(0, ParChunks, chunkSize = 1, workload = CpuBound):
            let lo = c * step
            let hi = if lo + step < n: lo + step else: n
            if lo < hi:
              stepRangeIter2(p, v, lo, hi)
    let dt = getMonoTime().ticks - t0
    if dt < best: best = dt
    var sum: float64 = 0.0
    for ch in chunks2[Pos, Vel](w, q):
      let p = ch.a
      for i in 0 ..< ch.len:
        sum = sum + float64(p[i].x) + float64(p[i].y) + float64(p[i].z)
    chk = int64(sum * 4.0)
  result = (best, chk)

proc benchParCompute(serial: bool): tuple[ns: int64, chk: int64] =
  var best = high(int64)
  var chk: int64 = 0
  for r in 0 ..< Reps:
    var w = initWorld()
    w.register(Pos)
    w.register(Vel)
    w.register(Health)
    discard w.spawnMany(200_000,
      Pos(x: 1.0'f32, y: 2.0'f32, z: 3.0'f32, pad: 0.0'f32),
      Vel(vx: 0.25'f32, vy: 0.5'f32, vz: 0.75'f32, pad: 0.0'f32),
      Health(hp: 100'i32, maxHp: 100'i32))
    var q = query(Pos, Vel, Health)
    q.sync(w)
    let t0 = getMonoTime().ticks
    for tick in 0 ..< 20:
      for ch in chunks3[Pos, Vel, Health](w, q):
        let p = ch.a
        let v = ch.b
        let h = ch.c
        let n = ch.len
        if serial:
          stepRangeCompute64(p, v, h, 0, n)
        else:
          let step = (n + ParChunks - 1) div ParChunks
          for c in `||<`(0, ParChunks, chunkSize = 1, workload = CpuBound):
            let lo = c * step
            let hi = if lo + step < n: lo + step else: n
            if lo < hi:
              stepRangeCompute64(p, v, h, lo, hi)
    let dt = getMonoTime().ticks - t0
    if dt < best: best = dt
    var sumHp: int64 = 0
    var sumPos: float64 = 0.0
    for ch in chunks3[Pos, Vel, Health](w, q):
      let p = ch.a
      let h = ch.c
      for i in 0 ..< ch.len:
        sumHp = sumHp + int64(h[i].hp)
        sumPos = sumPos + float64(p[i].x) + float64(p[i].y) + float64(p[i].z)
    chk = sumHp + int64(sumPos * 4.0)
  result = (best, chk)

proc benchParFrag16(serial: bool): tuple[ns: int64, chk: int64] =
  var best = high(int64)
  var chk: int64 = 0
  for r in 0 ..< Reps:
    var w = initWorld()
    w.register(Pos)
    w.register(Vel)
    w.register(Health)
    w.register(Tag0)
    w.register(Tag1)
    w.register(Tag2)
    w.register(Tag3)
    for combo in 0 ..< 16:
      var m = withBit(withBit(singleMask(compId(default(Pos))), compId(default(Vel))), compId(default(Health)))
      if (combo and 1) != 0: m = withBit(m, compId(default(Tag0)))
      if (combo and 2) != 0: m = withBit(m, compId(default(Tag1)))
      if (combo and 4) != 0: m = withBit(m, compId(default(Tag2)))
      if (combo and 8) != 0: m = withBit(m, compId(default(Tag3)))
      let tid = w.getOrCreateTable(m)
      let tIdx = int(tid)
      let startRow = w.tables[tIdx].pushRowsUninit(31_250)
      if w.tables[tIdx].entities.data != nil:
        let entDst = cast[ptr UncheckedArray[EntityId]](
          cast[uint](w.tables[tIdx].entities.data) + uint(startRow * sizeof(EntityId))
        )
        w.entities.reserveFreshSlots(31_250, tid, uint32(startRow), entDst)
      let colP = colPtr[Pos](w.tables[tIdx], compId(default(Pos)))
      let colV = colPtr[Vel](w.tables[tIdx], compId(default(Vel)))
      let colH = colPtr[Health](w.tables[tIdx], compId(default(Health)))
      if colP != nil and colV != nil and colH != nil:
        for i in 0 ..< 31_250:
          colP[startRow + i] = Pos(x: 1.0'f32, y: 2.0'f32, z: 3.0'f32, pad: 0.0'f32)
          colV[startRow + i] = Vel(vx: 0.25'f32, vy: 0.5'f32, vz: 0.75'f32, pad: 0.0'f32)
          colH[startRow + i] = Health(hp: 100'i32, maxHp: 100'i32)
    var q = query(Pos, Vel, Health)
    q.sync(w)
    let mCount = q.matches.len
    let t0 = getMonoTime().ticks
    for tick in 0 ..< 20:
      if serial:
        for ch in chunks3[Pos, Vel, Health](w, q):
          stepRangeCompute16(ch.a, ch.b, ch.c, 0, ch.len)
      else:
        let tablesPtr = addr w.tables[0]
        let matchesPtr = addr q.matches[0]
        for mi in `||<`(0, mCount, chunkSize = 1, workload = CpuBound):
          let mt = cast[ptr UncheckedArray[MatchedTable]](matchesPtr)[mi]
          let tbl = addr cast[ptr UncheckedArray[ArchetypeTable]](tablesPtr)[int(mt.tableId)]
          let n = tbl[].len
          let p = cast[ptr UncheckedArray[Pos]](tbl[].columns[int(mt.cols[0])].buf.data)
          let v = cast[ptr UncheckedArray[Vel]](tbl[].columns[int(mt.cols[1])].buf.data)
          let h = cast[ptr UncheckedArray[Health]](tbl[].columns[int(mt.cols[2])].buf.data)
          stepRangeCompute16(p, v, h, 0, n)
    let dt = getMonoTime().ticks - t0
    if dt < best: best = dt
    var sumHp: int64 = 0
    var sumPos: float64 = 0.0
    for ch in chunks3[Pos, Vel, Health](w, q):
      let p = ch.a
      let h = ch.c
      for i in 0 ..< ch.len:
        sumHp = sumHp + int64(h[i].hp)
        sumPos = sumPos + float64(p[i].x) + float64(p[i].y) + float64(p[i].z)
    chk = sumHp + int64(sumPos * 4.0)
  result = (best, chk)

proc emit(name: string; res: tuple[ns: int64, chk: int64]) =
  echo name, ",", res.ns, ",", res.chk

proc main() =
  ensureParPool()
  when defined(phalanxSerial):
    emit("par_iter2_1m_x20", benchParIter2(true))
    emit("par_compute_200k_x20", benchParCompute(true))
    emit("par_frag16_500k_x20", benchParFrag16(true))
  else:
    emit("par_iter2_1m_x20", benchParIter2(false))
    emit("par_compute_200k_x20", benchParCompute(false))
    emit("par_frag16_500k_x20", benchParFrag16(false))

main()
