#!/usr/bin/env python3
"""Multi-threaded head-to-head benchmark runner across all Phalanx ports
(Nimony std/parfor, Pure C++26 Clang/FTLC, Zig, Blood PoolTasks, CleverLang par for)
vs concurrent Flecs, EnTT, and bevy_ecs, with strict bit-identical checksum parity."""
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NIMONY = os.environ.get(
    "NIMONY",
    "/Users/s/.gemini/antigravity/brain/f5b5c817-3826-4a3f-b89b-450cd0553f8f/scratch/refs/nimony/bin/nimony",
)
BUILD = os.path.join(ROOT, "benchmarks", "build", "par")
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

    print("Building Phalanx-C (1T serial baseline, Nimony C/Clang)...")
    phx_1t = os.path.join(BUILD, "phalanx_par_1t")
    run_cmd([
        NIMONY, "c", "--cc:clang", "--linker:clang", "--opt:speed",
        "-d:release", "-d:useLibc", "-d:phalanxSerial",
        "--nimcache:" + os.path.join(BUILD, "nc_1t"),
        "-o:" + phx_1t, "benchmarks/phalanx_par_bench.nim",
    ])
    bins.append(("Phx-C 1T", phx_1t))

    print("Building Phalanx-C (Par, Nimony std/parfor CpuBound)...")
    phx_par = os.path.join(BUILD, "phalanx_par_c")
    run_cmd([
        NIMONY, "c", "--cc:clang", "--linker:clang", "--opt:speed",
        "-d:release", "-d:useLibc",
        "--nimcache:" + os.path.join(BUILD, "nc_par"),
        "-o:" + phx_par, "benchmarks/phalanx_par_bench.nim",
    ])
    bins.append(("Phx-C Par", phx_par))

    print("Building Phalanx-Native (Par, Nimony AArch64 std/parfor)...")
    phx_par_n = os.path.join(BUILD, "phalanx_par_n")
    run_cmd([
        NIMONY, "n", "--opt:speed", "-d:release",
        "--nimcache:" + os.path.join(BUILD, "nc_par_n"),
        "-o:" + phx_par_n, "benchmarks/phalanx_par_bench.nim",
    ])
    bins.append(("Phx-Nat Par", phx_par_n))

    print("Building Pure C++26 (Par, Clang++ -O3 -mcpu=native -pthread)...")
    cpp_clang = os.path.join(BUILD, "cpp26_clang_par")
    run_cmd([
        "clang++", "-std=c++23", "-O3", "-mcpu=native", "-DNDEBUG", "-pthread",
        "ports/cpp23_ftlc/par_bench.cpp", "-o", cpp_clang,
    ])
    bins.append(("C++26-Clg", cpp_clang))

    ftlc = find_tool("ftlc", ("~/.ftlc/bin",))
    if ftlc:
        print("Building Pure C++26 (Par, FTLC -std=c++26)...")
        cpp_ftlc = os.path.join(BUILD, "cpp26_ftlc_par")
        run_cmd([ftlc, "-std=c++26", "ports/cpp23_ftlc/par_bench.cpp", "-o", cpp_ftlc])
        bins.append(("C++26-FTLC", cpp_ftlc))

    zig = find_tool("zig", ("/opt/homebrew/bin", "/usr/local/bin"))
    if zig:
        print("Building Phalanx-Zig (Par, -OReleaseFast -mcpu=native)...")
        zig_bin = os.path.join(BUILD, "zig_par")
        run_cmd([
            zig, "build-exe", "-lc", "-OReleaseFast", "-mcpu=native",
            "-femit-bin=" + zig_bin, "ports/zig/par_bench.zig",
        ])
        bins.append(("Zig Par", zig_bin))

    blood = find_tool("blood", ("~/.blood/bin",))
    if blood:
        print("Building Phalanx-Blood (Par, PoolTasks --opt 3 --lto thin)...")
        blood_bin = os.path.join(BUILD, "blood_par")
        blood_env = os.environ.copy()
        blood_env["BLOOD_CPU"] = "native"
        run_cmd(
            [blood, "build", "phalanx.par.main", "--opt", "3", "--lto", "thin", "-o", blood_bin],
            cwd=os.path.join(ROOT, "ports", "blood"),
            env=blood_env,
        )
        bins.append(("Blood Par", blood_bin))

    clever = find_tool("clever", ("~/.clever/bin",))
    if clever:
        print("Building Phalanx-Clever (Par, --via-c --release)...")
        clv_c = os.path.join(BUILD, "clever_par_c")
        run_cmd([
            clever, "c", "ports/clever/par_bench.clvr",
            "--exe", "--via-c", "--release", "-o", clv_c,
        ])
        bins.append(("Clv-C Par", clv_c))

        llvm_dir = "/opt/homebrew/opt/llvm@22/bin"
        if os.path.isfile(os.path.join(llvm_dir, "opt")):
            print("Building Phalanx-Clever (Par, LLVM 22 --release)...")
            clv_llvm = os.path.join(BUILD, "clever_par_llvm")
            clv_env = os.environ.copy()
            clv_env["PATH"] = llvm_dir + ":" + clv_env.get("PATH", "")
            run_cmd([
                clever, "c", "ports/clever/par_bench.clvr",
                "--exe", "--release", "-o", clv_llvm,
            ], env=clv_env)
            bins.append(("Clv-LL Par", clv_llvm))

    print("Building Flecs v4.0.4 (Par, native ecs_set_threads)...")
    flecs_bin = os.path.join(BUILD, "flecs_par")
    run_cmd([
        "clang", "-std=c11", "-O3", "-mcpu=native", "-DNDEBUG", "-DFLECS_NDEBUG", "-pthread",
        "-Ibenchmarks/vendor/flecs",
        "benchmarks/vendor/flecs/flecs.c",
        "benchmarks/c_flecs/flecs_par_bench.c",
        "-o", flecs_bin,
    ])
    bins.append(("Flecs Par", flecs_bin))

    print("Building EnTT v3.14.0 (Par, pthread worker pool)...")
    entt_bin = os.path.join(BUILD, "entt_par")
    run_cmd([
        "clang++", "-std=c++20", "-O3", "-mcpu=native", "-DNDEBUG", "-pthread",
        "-Ibenchmarks/vendor/entt",
        "benchmarks/cpp_entt/entt_par_bench.cpp",
        "-o", entt_bin,
    ])
    bins.append(("EnTT Par", entt_bin))

    print("Building bevy_ecs 0.15 (Par, native par_iter_mut + ComputeTaskPool)...")
    bevy_env = os.environ.copy()
    bevy_env["RUSTFLAGS"] = "-C target-cpu=native"
    run_cmd(
        ["cargo", "build", "--release", "--offline", "--bin", "par_bench"],
        cwd=os.path.join(ROOT, "benchmarks", "rust_bevy"),
        env=bevy_env,
    )
    bevy_bin = os.path.join(ROOT, "benchmarks", "rust_bevy", "target", "release", "par_bench")
    bins.append(("bevy Par", bevy_bin))

    print("\nRunning all parallel benchmarks...")
    results = {}
    for label, path in bins:
        print(f"  -> {label}...")
        results[label] = parse_csv(run_cmd([path]))

    benches = list(results["Phx-C 1T"].keys())
    for b in benches:
        expected = results["Phx-C 1T"][b][1]
        for eng, data in results.items():
            if b not in data:
                print(f"MISSING BENCHMARK {b} in {eng}", file=sys.stderr)
                sys.exit(1)
            got = data[b][1]
            if got != expected:
                print(f"CHECKSUM MISMATCH on {b}: {eng}={got} vs Phx-C 1T={expected}",
                      file=sys.stderr)
                sys.exit(1)

    labels = [lbl for lbl, _ in bins]
    print(f"\nAll parallel checksums verified bit-identical across {len(labels)} binaries!\n")

    col_w = 12
    hdr = f"{'Benchmark':<22}" + "".join(f"{lbl:>{col_w}}" for lbl in labels)
    print(hdr)
    print("-" * len(hdr))
    for b in benches:
        row = f"{b:<22}"
        for lbl in labels:
            ms = results[lbl][b][0] / 1e6
            row += f"{ms:>{col_w - 3}.3f} ms"
        print(row)

    print("\nSpeedup vs Phx-C 1T (serial baseline):")
    print(hdr)
    print("-" * len(hdr))
    for b in benches:
        base = results["Phx-C 1T"][b][0]
        row = f"{b:<22}"
        for lbl in labels:
            sp = base / results[lbl][b][0]
            row += f"{sp:>{col_w - 1}.2f}x"
        print(row)


if __name__ == "__main__":
    main()
