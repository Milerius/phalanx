#!/usr/bin/env python3
"""Enforces Phalanx ratchets from ratchets.toml."""
import hashlib
import os
import re
import sys
import tomllib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def load_toml(rel):
    with open(os.path.join(ROOT, rel), "rb") as f:
        return tomllib.load(f)


def check_file_ratchets(cfg):
    errors = []
    max_file = cfg["code"]["max_source_file_lines"]
    max_proc = cfg["code"]["max_proc_lines"]
    max_dashes = cfg["code"]["forbidden_dashes_max"]
    max_assumes = cfg["code"]["max_assume_pragmas_in_src"]
    req_contracts = cfg["code"]["require_static_contracts"]

    assume_count = 0
    dash_count = 0

    # Check dashes across src/, tests/, docs/, proofs/, scripts/, README.md
    for dirpath, dirnames, filenames in os.walk(ROOT):
        dirnames[:] = [
            d for d in dirnames
            if d not in (".git", "nimcache", "build", "target", "vendor", "coverage")
        ]
        for fn in filenames:
            if not fn.endswith((".nim", ".md", ".toml", ".py", ".sh", ".lean", ".tla", ".mjs")):
                continue
            full = os.path.join(dirpath, fn)
            rel = os.path.relpath(full, ROOT)
            text = open(full, "r", encoding="utf-8", errors="ignore").read()
            for ch in ("\u2014", "\u2013"):
                cnt = text.count(ch)
                if cnt:
                    dash_count += cnt
                    errors.append(f"Forbidden dash U+{ord(ch):04X} ({cnt}x) in {rel}")

    src_root = os.path.join(ROOT, "src", "phalanx")
    for fn in sorted(os.listdir(src_root)):
        if not fn.endswith(".nim"):
            continue
        full = os.path.join(src_root, fn)
        rel = os.path.relpath(full, ROOT)
        lines = open(full, "r", encoding="utf-8").read().splitlines()
        if len(lines) > max_file:
            errors.append(f"{rel}: {len(lines)} lines > max {max_file}")

        text = "\n".join(lines)
        if req_contracts and fn != "specs.nim":
            if '{.feature: "staticContracts".}' not in text:
                errors.append(f"{rel}: missing {{.feature: \"staticContracts\".}}")

        assume_count += len(re.findall(r"\{\.\s*assume\s*:", text))

        # Check proc/func/iterator line lengths
        cur_name = None
        cur_start = 0
        for idx, line in enumerate(lines, start=1):
            m = re.match(r"^(proc|func|iterator|template)\s+([^\(\[\*:]+)", line)
            if m:
                if cur_name is not None:
                    length = idx - cur_start
                    if length > max_proc:
                        errors.append(f"{rel}:{cur_start} {cur_name} is {length} lines > max {max_proc}")
                cur_name = f"{m.group(1)} {m.group(2).strip()}"
                cur_start = idx
        if cur_name is not None:
            length = len(lines) - cur_start + 1
            if length > max_proc:
                errors.append(f"{rel}:{cur_start} {cur_name} is {length} lines > max {max_proc}")

    if dash_count > max_dashes:
        errors.append(f"Total forbidden dashes {dash_count} > {max_dashes}")
    if assume_count > max_assumes:
        errors.append(f"Total {{.assume.}} pragmas {assume_count} > {max_assumes}")

    return errors


def check_manifest(cfg):
    errors = []
    manifest_rel = cfg["formal"]["manifest_path"]
    manifest_path = os.path.join(ROOT, manifest_rel)
    if not os.path.exists(manifest_path):
        return [f"Missing formal manifest: {manifest_rel}"]
    m = load_toml(manifest_rel)
    for entry in m.get("covered", []):
        rel = entry["file"]
        full = os.path.join(ROOT, rel)
        if not os.path.exists(full):
            errors.append(f"Manifest covered file missing: {rel}")
            continue
        actual = hashlib.sha256(open(full, "rb").read()).hexdigest()[:16]
        expected = entry.get("sha256_prefix", "")
        if expected and actual != expected:
            errors.append(
                f"Formal proof drift detected on {rel}: manifest={expected} actual={actual} "
                "(re-verify proofs and update formal-manifest.toml)"
            )
    return errors


def main():
    cfg = load_toml("ratchets.toml")
    errors = []
    errors.extend(check_file_ratchets(cfg))
    errors.extend(check_manifest(cfg))

    wasm_path = os.path.join(ROOT, "nimcache", "w", "twaxmt29q", "twasm_smoke.wasm")
    if os.path.exists(wasm_path):
        sz = os.path.getsize(wasm_path)
        limit = cfg["wasm"]["max_core_wasm_bytes"]
        if sz > limit:
            errors.append(f"WASM binary {sz} B exceeds ceiling {limit} B")
        else:
            print(f"[ratchet] WASM binary size: {sz} B <= {limit} B (OK)")

    if errors:
        for e in errors:
            print(f"[ratchet FAIL] {e}", file=sys.stderr)
        sys.exit(1)
    print("[ratchet] All code, staticContracts, dash, WASM, and formal-manifest ratchets PASS")


if __name__ == "__main__":
    main()
