#!/usr/bin/env python3
"""Head-to-head benchmark runner for Phalanx (Nimony, C++26/FTLC, C++26/Clang,
Zig, Blood, CleverLang) vs EnTT, Flecs, and bevy_ecs with strict checksum parity."""
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NIMONY = os.environ.get(
    "NIMONY",
    "/Users/s/.gemini/antigravity/brain/f5b5c817-3826-4a3f-b89b-450cd0553f8f/scratch/refs/nimony/bin/nimony",
)
BUILD = os.path.join(ROOT, "benchmarks", "build")
os.makedirs(BUILD, exist_ok=True)


def find_tool(name, extra_dirs=()):
    p = shutil.which(name)
    if p:
        return p
    home = os.path.expanduser("~")
    for d in extra_dirs:
        cand = os.path.join(d.replace("~", home), name)
        if os.path.isfile(cand) and os.access(cand, os.X_OK):
            return cand
    return None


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
    bins = []

    print("Building Phalanx (Nimony C/Clang --opt:speed -d:useLibc)...")
    phalanx_c = os.path.join(BUILD, "phalanx_c")
    run_cmd([NIMONY, "c", "--cc:clang", "--linker:clang", "--opt:speed",
             "-d:release", "-d:useLibc",
             "--nimcache:" + os.path.join(BUILD, "nc_c"),
             "-o:" + phalanx_c, "benchmarks/phalanx_bench.nim"])
    bins.append(("Phalanx-C", phalanx_c))

    print("Building Phalanx (Nimony Native AArch64 --opt:speed)...")
    phalanx_n = os.path.join(BUILD, "phalanx_n")
    run_cmd([NIMONY, "n", "--opt:speed", "-d:release",
             "--nimcache:" + os.path.join(BUILD, "nc_n"),
             "-o:" + phalanx_n, "benchmarks/phalanx_bench.nim"])
    bins.append(("Phalanx-Nat", phalanx_n))

    print("Building Phalanx (Pure C++23/26, Clang++ -O3 -mcpu=native)...")
    cpp_clang = os.path.join(BUILD, "phalanx_cpp_clang")
    run_cmd([
        "clang++", "-std=c++23", "-O3", "-mcpu=native", "-DNDEBUG",
        "ports/cpp23_ftlc/bench.cpp", "-o", cpp_clang,
    ])
    bins.append(("C++26-Clang", cpp_clang))

    ftlc = find_tool("ftlc", ("~/.ftlc/bin",))
    if ftlc:
        print("Building Phalanx (Pure C++26, FTLC -O3 default)...")
        cpp_ftlc = os.path.join(BUILD, "phalanx_ftlc")
        run_cmd([ftlc, "-std=c++26", "ports/cpp23_ftlc/bench.cpp", "-o", cpp_ftlc])
        bins.append(("C++26-FTLC", cpp_ftlc))

    zig = find_tool("zig", ("/opt/homebrew/bin", "/usr/local/bin"))
    if zig:
        print("Building Phalanx (Zig -OReleaseFast -mcpu=native)...")
        zig_bin = os.path.join(BUILD, "phalanx_zig")
        run_cmd([
            zig, "build-exe", "-lc", "-OReleaseFast", "-mcpu=native",
            "-femit-bin=" + zig_bin, "ports/zig/bench.zig",
        ])
        bins.append(("Phalanx-Zig", zig_bin))

    blood = find_tool("blood", ("~/.blood/bin",))
    if blood:
        print("Building Phalanx (Blood --opt 3 --lto thin BLOOD_CPU=native)...")
        blood_bin = os.path.join(BUILD, "phalanx_blood")
        blood_env = os.environ.copy()
        blood_env["BLOOD_CPU"] = "native"
        run_cmd(
            [blood, "build", "phalanx.main", "--opt", "3", "--lto", "thin", "-o", blood_bin],
            cwd=os.path.join(ROOT, "ports", "blood"),
            env=blood_env,
        )
        bins.append(("Blood", blood_bin))

    clever = find_tool("clever", ("~/.clever/bin",))
    if clever:
        proofs_json = os.path.join(BUILD, "phalanx_clever.proofs.json")
        if not os.path.exists(proofs_json):
            print("Proving Phalanx (CleverLang 49 laws)...")
            run_cmd([clever, "prove", "ports/clever/phalanx.clvr", "-o", proofs_json])
        print("Building Phalanx (CleverLang --via-c --release --use-proofs)...")
        clever_c = os.path.join(BUILD, "phalanx_clever_c")
        run_cmd([
            clever, "c", "ports/clever/phalanx.clvr",
            "--use-proofs", proofs_json, "--exe", "--via-c", "--release",
            "-o", clever_c,
        ])
        bins.append(("Clever-C", clever_c))

        llvm_dir = "/opt/homebrew/opt/llvm@22/bin"
        if os.path.isfile(os.path.join(llvm_dir, "opt")):
            print("Building Phalanx (CleverLang direct LLVM 22 --release --use-proofs)...")
            clever_llvm = os.path.join(BUILD, "phalanx_clever_llvm")
            clv_env = os.environ.copy()
            clv_env["PATH"] = llvm_dir + ":" + clv_env.get("PATH", "")
            run_cmd([
                clever, "c", "ports/clever/phalanx.clvr",
                "--use-proofs", proofs_json, "--exe", "--release",
                "-o", clever_llvm,
            ], env=clv_env)
            bins.append(("Clever-LLVM", clever_llvm))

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
    bins.append(("EnTT", entt_bin))

    print("Building Flecs v4.0.4 (clang -O3 -mcpu=native)...")
    flecs_bin = os.path.join(BUILD, "flecs_bench")
    run_cmd([
        "clang", "-std=c11", "-O3", "-mcpu=native", "-DNDEBUG", "-DFLECS_NDEBUG",
        "-Ibenchmarks/vendor/flecs",
        "benchmarks/vendor/flecs/flecs.c",
        "benchmarks/c_flecs/flecs_bench.c",
        "-o", flecs_bin,
    ])
    bins.append(("Flecs", flecs_bin))

    print("Building bevy_ecs 0.15 (cargo --release, target-cpu=native)...")
    bevy_env = os.environ.copy()
    bevy_env["RUSTFLAGS"] = "-C target-cpu=native"
    run_cmd(["cargo", "build", "--release", "--offline"],
            cwd=os.path.join(ROOT, "benchmarks", "rust_bevy"), env=bevy_env)
    bevy_bin = os.path.join(ROOT, "benchmarks", "rust_bevy", "target", "release", "bevy_ecs_bench")
    bins.append(("bevy_ecs", bevy_bin))

    print("\nRunning all benchmarks...")
    results = {}
    for label, path in bins:
        results[label] = parse_csv(run_cmd([path]))

    wasm_out = run_cmd(["node", "benchmarks/wasm_runner.mjs", wasm_path, "bench"]).strip()
    wparts = wasm_out.split(",")
    wasm_ns, wasm_chk, wasm_bytes = int(wparts[1]), int(wparts[2]), int(wparts[3])

    # Verify strict bit-identical checksum parity across EVERY engine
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

    labels = [lbl for lbl, _ in bins]
    print(f"\nAll checksums verified bit-identical across {len(labels)} native engines + WASM32!\n")

    col_w = 13
    hdr = f"{'Benchmark':<22}" + "".join(f"{lbl:>{col_w}}" for lbl in labels)
    print(hdr)
    print("-" * len(hdr))
    for b in benches:
        row = f"{b:<22}"
        for lbl in labels:
            ms = results[lbl][b][0] / 1e6
            row += f"{ms:>{col_w - 3}.3f} ms"
        print(row)

    print(f"\nPhalanx WASM32 (zero-toolchain nimony w, Node V8): "
          f"iter2_100k_x50 = {wasm_ns/1e6:.3f} ms | binary = {wasm_bytes} B ({wasm_bytes/1024:.1f} KiB) | checksum = {wasm_chk}")


if __name__ == "__main__":
    main()
