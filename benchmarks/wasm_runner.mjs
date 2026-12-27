#!/usr/bin/env node
import fs from 'node:fs';
import { performance } from 'node:perf_hooks';

const wasmPath = process.argv[2];
const mode = process.argv[3] || 'smoke';
const bytes = fs.readFileSync(wasmPath);

let stdoutBuf = '';
const imports = {
  env: {
    nim_write(ptr, len) {
      const mem = new Uint8Array(instance.exports.memory.buffer, ptr, len);
      stdoutBuf += Buffer.from(mem).toString('utf8');
      return len;
    },
    nim_exit(code) {
      if (code !== 0) {
        console.error(`WASM exited with code ${code}`);
        process.exit(code);
      }
    }
  }
};

const { instance } = await WebAssembly.instantiate(bytes, imports);
if (typeof instance.exports._start === 'function') {
  instance.exports._start();
}

if (mode === 'smoke') {
  const checksum = instance.exports.phalanx_wasm_checksum(1000, 10);
  // Each entity starts at (1+2+3)=6, adds (0.25+0.5+0.75)=1.5 per tick * 10 = 15 -> 21.0
  // 1000 * 21.0 * 4 = 84000
  if (checksum !== 84000n) {
    console.error(`WASM checksum mismatch: got ${checksum}, expected 84000`);
    process.exit(1);
  }
  console.log(`phalanx wasm smoke: PASS (size=${bytes.length} B, checksum=${checksum})`);
} else if (mode === 'bench') {
  const N = 100000;
  const TICKS = 50;
  // Warmup
  instance.exports.phalanx_wasm_checksum(1000, 2);
  let bestNs = Number.MAX_SAFE_INTEGER;
  let lastChecksum = 0n;
  for (let r = 0; r < 5; r++) {
    const t0 = performance.now();
    lastChecksum = instance.exports.phalanx_wasm_checksum(N, TICKS);
    const dtNs = Math.round((performance.now() - t0) * 1e6);
    if (dtNs < bestNs) bestNs = dtNs;
  }
  console.log(`wasm_iter2_100k_x50,${bestNs},${lastChecksum},${bytes.length}`);
} else if (mode === 'run') {
  if (stdoutBuf.length > 0) process.stdout.write(stdoutBuf);
}
