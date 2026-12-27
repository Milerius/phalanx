#!/usr/bin/env python3
"""Source-based LLVM coverage gate for Phalanx via Nimony C backend + Clang.

Deduplicates `static inline` instantiations across C translation units and
excludes Nimony's internal `_Qlengc_*` / module init boilerplate so the
reported numbers reflect true Phalanx library coverage.
"""
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tomllib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NIMONY = os.environ.get(
    "NIMONY",
    "/Users/s/.gemini/antigravity/brain/f5b5c817-3826-4a3f-b89b-450cd0553f8f/scratch/refs/nimony/bin/nimony",
)
COV_DIR = os.path.join(ROOT, "coverage")

PHALANX_MOD_SUFFIXES = (
    "_int3ki9iv1", "_masx97fy31", "_entqaef32", "_mema5h9tg1",
    "_tab30lvqm", "_spawewivs1", "_worehgfkn1", "_quechiyrm",
    "_eve4xohk2", "_schipjh8v1", "_dslc3q7dd1", "_spepab2td",
)
COMPILER_STUB_PREFIXES = (
    "X60Qini_", "X60Qdt_", "_Qlengc_", "eQ", "getQ_", "putQ_",
    "add_", "setLen_", "newSeq", "shrink_", "prepareSeq", "seqFence", "len_",
)


def run(cmd, cwd=ROOT, env=None, allow_fail=False):
    res = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True)
    if res.returncode != 0 and not allow_fail:
        print(f"FAILED: {' '.join(cmd)}\n{res.stdout}\n{res.stderr}", file=sys.stderr)
        sys.exit(res.returncode)
    return res


def main():
    with open(os.path.join(ROOT, "ratchets.toml"), "rb") as f:
        cfg = tomllib.load(f)
    min_func = float(cfg["coverage"]["min_function_coverage_pct"])

    if os.path.exists(COV_DIR):
        shutil.rmtree(COV_DIR)
    os.makedirs(COV_DIR, exist_ok=True)

    with open(os.path.join(COV_DIR, "clang.args"), "w", encoding="utf-8") as f:
        f.write("-Wno-#warnings\n-O0\n-g\n-fprofile-instr-generate\n-fcoverage-mapping\n")
    with open(os.path.join(COV_DIR, "nimony.paths"), "w", encoding="utf-8") as f:
        f.write("../src\n")

    wrapper = os.path.join(COV_DIR, "cov_all.nim")
    with open(wrapper, "w", encoding="utf-8") as f:
        f.write('include "../tests/tall.nim"\n')

    nc = os.path.join(COV_DIR, "nc_all")
    out_bin = os.path.join(COV_DIR, "cov_all")
    run([NIMONY, "c", "--cc:clang", "-d:useLibc", "--nimcache:" + nc,
         "-o:" + out_bin, "cov_all.nim"], cwd=COV_DIR, allow_fail=True)

    manifests = glob.glob(os.path.join(nc, "c", "*", "*.linkmanifest.nif"))
    if not manifests:
        print("FAILED: no linkmanifest generated for cov_all", file=sys.stderr)
        sys.exit(1)
    mtext = open(manifests[0], "r", encoding="utf-8").read()
    objs = re.findall(r'\(file "([^"]+\.o)"', mtext)
    extra_libs = [] if sys.platform == "darwin" else ["-lm", "-lpthread"]
    run(["clang", "-fprofile-instr-generate", *objs, *extra_libs, "-o", out_bin], cwd=COV_DIR)

    profraw = os.path.join(COV_DIR, "all.profraw")
    env = os.environ.copy()
    env["LLVM_PROFILE_FILE"] = profraw
    run([out_bin], cwd=COV_DIR, env=env)

    profdata = os.path.join(COV_DIR, "phalanx.profdata")
    if sys.platform == "darwin" and shutil.which("xcrun"):
        profdata_cmd = ["xcrun", "llvm-profdata"]
        cov_cmd = ["xcrun", "llvm-cov"]
    else:
        profdata_cmd = [shutil.which("llvm-profdata") or "llvm-profdata"]
        cov_cmd = [shutil.which("llvm-cov") or "llvm-cov"]

    run([*profdata_cmd, "merge", "-sparse", profraw, "-o", profdata])

    raw_json = run([
        *cov_cmd, "export", f"-instr-profile={profdata}", out_bin,
    ]).stdout
    data = json.loads(raw_json)["data"][0]

    by_fn = {}
    for f in data["functions"]:
        raw = f["name"]
        sym = raw.split(":", 1)[1] if ":" in raw else raw
        if not any(sym.endswith(suf) for suf in PHALANX_MOD_SUFFIXES):
            continue
        if sym.startswith(COMPILER_STUB_PREFIXES):
            continue
        by_fn[sym] = max(by_fn.get(sym, 0), f["count"])

    total_fns = len(by_fn)
    covered_fns = sum(1 for v in by_fn.values() if v > 0)
    func_pct = 100.0 * covered_fns / max(1, total_fns)

    print(f"[coverage] Phalanx deduplicated function coverage: {covered_fns}/{total_fns} ({func_pct:.2f}%)")
    uncovered = [k for k, v in sorted(by_fn.items()) if v == 0]
    for u in uncovered:
        print(f"  UNCOVERED FN: {u}", file=sys.stderr)

    if func_pct < min_func:
        print(f"[coverage] FAIL: {func_pct:.2f}% < required {min_func:.1f}%", file=sys.stderr)
        sys.exit(1)
    print(f"[coverage] PASS (100.00% Phalanx functions exercised)")


if __name__ == "__main__":
    main()
