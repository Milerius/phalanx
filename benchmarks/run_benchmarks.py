#!/usr/bin/env python3
"""Head-to-head benchmark runner for Phalanx vs EnTT, Flecs, and bevy_ecs."""
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NIMONY = os.environ.get(
    "NIMONY",
    "/Users/s/.gemini/antigravity/brain/f5b5c817-3826-4a3f-b89b-450cd0553f8f/scratch/refs/nimony/bin/nimony",
)
BUILD = os.path.join(ROOT, "benchmarks", "build")
os.makedirs(BUILD, exist_ok=True)


def run_cmd(cmd, cwd=ROOT, env=None):
    res = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True)
    if res.returncode != 0:
        print(f"FAILED: {' '.join(cmd)}\n{res.stdout}\n{res.stderr}", file=sys.stderr)
        sys.exit(res.returncode)
    return res.stdout


def parse_csv(out):
    rows = {}
    for line in out.strip().splitlines():
        parts = line.strip().split(",")
        if len(parts) == 3:
            rows[parts[0]] = (int(parts[1]), int(parts[2]))
    return rows


def main():
    print("Building Phalanx (C/Clang --opt:speed -d:useLibc)...")
    phalanx_c = os.path.join(BUILD, "phalanx_c")
    run_cmd([NIMONY, "c", "--cc:clang", "--linker:clang", "--opt:speed",
             "-d:release", "-d:useLibc",
             "--nimcache:" + os.path.join(BUILD, "nc_c"),
             "-o:" + phalanx_c, "benchmarks/phalanx_bench.nim"])

    print("Building Phalanx (Native AArch64 --opt:speed)...")
    phalanx_n = os.path.join(BUILD, "phalanx_n")
    run_cmd([NIMONY, "n", "--opt:speed", "-d:release",
             "--nimcache:" + os.path.join(BUILD, "nc_n"),
             "-o:" + phalanx_n, "benchmarks/phalanx_bench.nim"])

    print("Building Phalanx (WASM32)...")
    wasm_nc = os.path.join(BUILD, "nc_w")
    run_cmd([NIMONY, "w", "--nimcache:" + wasm_nc, "tests/twasm_smoke.nim"])
    wasm_path = os.path.join(wasm_nc, "w", "twaxmt29q", "twasm_smoke.wasm")

    print("Building EnTT v3.14.0 (clang++ -O3 -mcpu=native)...")
    entt_bin = os.path.join(BUILD, "entt_bench")
    run_cmd([
        "clang++", "-std=c++20", "-O3", "-mcpu=native", "-DNDEBUG",
        "-Ibenchmarks/vendor/entt", "benchmarks/cpp_entt/entt_bench.cpp",
        "-o", entt_bin,
    ])

    print("Building Flecs v4.0.4 (clang -O3 -mcpu=native)...")
    flecs_bin = os.path.join(BUILD, "flecs_bench")
    run_cmd([
        "clang", "-std=c11", "-O3", "-mcpu=native", "-DNDEBUG", "-DFLECS_NDEBUG",
        "-Ibenchmarks/vendor/flecs",
        "benchmarks/vendor/flecs/flecs.c",
        "benchmarks/c_flecs/flecs_bench.c",
        "-o", flecs_bin,
    ])

    print("Building bevy_ecs 0.15 (cargo --release, target-cpu=native)...")
    bevy_env = os.environ.copy()
    bevy_env["RUSTFLAGS"] = "-C target-cpu=native"
    run_cmd(["cargo", "build", "--release", "--offline"],
            cwd=os.path.join(ROOT, "benchmarks", "rust_bevy"), env=bevy_env)
    bevy_bin = os.path.join(ROOT, "benchmarks", "rust_bevy", "target", "release", "bevy_ecs_bench")

    print("\nRunning all benchmarks...")
    results = {
        "Phalanx-C": parse_csv(run_cmd([phalanx_c])),
        "Phalanx-Native": parse_csv(run_cmd([phalanx_n])),
        "EnTT": parse_csv(run_cmd([entt_bin])),
        "Flecs": parse_csv(run_cmd([flecs_bin])),
        "bevy_ecs": parse_csv(run_cmd([bevy_bin])),
    }

    wasm_out = run_cmd(["node", "benchmarks/wasm_runner.mjs", wasm_path, "bench"]).strip()
    wparts = wasm_out.split(",")
    wasm_ns, wasm_chk, wasm_bytes = int(wparts[1]), int(wparts[2]), int(wparts[3])

    # Verify checksum parity across EVERY engine
    benches = list(results["Phalanx-C"].keys())
    for b in benches:
        expected = results["Phalanx-C"][b][1]
        for eng, data in results.items():
            got = data[b][1]
            if got != expected:
                print(f"CHECKSUM MISMATCH on {b}: {eng}={got} vs Phalanx-C={expected}",
                      file=sys.stderr)
                sys.exit(1)

    if wasm_chk != results["Phalanx-C"]["iter2_100k_x50"][1]:
        print(f"WASM CHECKSUM MISMATCH: {wasm_chk} vs {results['Phalanx-C']['iter2_100k_x50'][1]}",
              file=sys.stderr)
        sys.exit(1)

    print("\nAll checksums verified bit-identical across Phalanx-C, Phalanx-Native, Phalanx-WASM, EnTT, Flecs, and bevy_ecs!\n")
    hdr = f"{'Benchmark':<24} {'Phalanx-C':>11} {'Phalanx-Nat':>11} {'EnTT':>11} {'Flecs':>11} {'bevy_ecs':>11}  {'Phalanx-C vs Best':>17}"
    print(hdr)
    print("-" * len(hdr))
    for b in benches:
        pc = results["Phalanx-C"][b][0]
        pn = results["Phalanx-Native"][b][0]
        en = results["EnTT"][b][0]
        fl = results["Flecs"][b][0]
        bv = results["bevy_ecs"][b][0]
        best_comp = min(en, fl, bv)
        ratio = best_comp / pc
        tag = f"{ratio:.2f}x FASTER" if ratio >= 1.0 else f"{1.0/ratio:.2f}x slower"
        print(
            f"{b:<24} {pc/1e6:>8.3f} ms {pn/1e6:>8.3f} ms {en/1e6:>8.3f} ms "
            f"{fl/1e6:>8.3f} ms {bv/1e6:>8.3f} ms  {tag:>17}"
        )

    print(f"\nPhalanx WASM32 (zero-toolchain nimony w, Node V8): "
          f"iter2_100k_x50 = {wasm_ns/1e6:.3f} ms | binary = {wasm_bytes} B ({wasm_bytes/1024:.1f} KiB) | checksum = {wasm_chk}")


if __name__ == "__main__":
    main()
