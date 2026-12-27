## WASM32 smoke & benchmark export module.
## Built with `nimony w tests/twasm_smoke.nim` and executed in Node.

import phalanx

type
  Pos = object
    x*, y*, z*: float32
  Vel = object
    vx*, vy*, vz*: float32

const
  CidPos = ComponentId(0)
  CidVel = ComponentId(1)

proc phalanx_wasm_checksum*(entityCount: int32; ticks: int32): int64 {.exportc.} =
  var w = initWorld()
  registerType[Pos](w, CidPos)
  registerType[Vel](w, CidVel)
  let nEnt = int(entityCount)
  if nEnt > 0:
    discard w.spawnBatch2(nEnt,
      CidPos, Pos(x: 1.0'f32, y: 2.0'f32, z: 3.0'f32),
      CidVel, Vel(vx: 0.25'f32, vy: 0.5'f32, vz: 0.75'f32))
  var q = initQuery2(CidPos, CidVel)
  for t in 0 ..< int(ticks):
    for ch in chunks2[Pos, Vel](w, q):
      let pos = ch.a
      let vel = ch.b
      for i in 0 ..< ch.len:
        pos[i].x = pos[i].x + vel[i].vx
        pos[i].y = pos[i].y + vel[i].vy
        pos[i].z = pos[i].z + vel[i].vz
  var sum: float64 = 0.0
  for ch in chunks2[Pos, Vel](w, q):
    let pos = ch.a
    for i in 0 ..< ch.len:
      sum = sum + float64(pos[i].x) + float64(pos[i].y) + float64(pos[i].z)
  result = int64(sum * 4.0)
