#!/usr/bin/env python3
"""TLC model-checker gate for Phalanx TLA+ specs with break-the-fix checks.

Verifies:
  1. `entity_lifecycle.tla` passes all invariants (`InjectBug = "none"`).
  2. `entity_lifecycle.tla` FAILS loudly on `NoStaleHandleReuse` when
     `InjectBug = "skip_gen_bump"`.
  3. `archetype_migration.tla` passes all invariants (`InjectBug = "none"`).
  4. `archetype_migration.tla` FAILS loudly on `BijectionInvariant` when
     `InjectBug = "skip_relocate"`.
"""
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TLA_DIR = os.path.join(ROOT, "proofs", "tla")


def find_java():
    candidates = []
    if os.environ.get("JAVA_HOME"):
        candidates.append(os.path.join(os.environ["JAVA_HOME"], "bin", "java"))
    candidates.extend([
        "/opt/homebrew/opt/openjdk@21/bin/java",
        "/opt/homebrew/opt/openjdk/bin/java",
        shutil.which("java") or "",
    ])
    for c in candidates:
        if c and os.path.isfile(c):
            res = subprocess.run([c, "-version"], capture_output=True, text=True)
            if res.returncode == 0:
                return c
    return None


def find_tla_jar():
    candidates = [
        os.environ.get("TLA2TOOLS_JAR", ""),
        os.path.join(ROOT, ".cache", "tla", "tla2tools.jar"),
        "/usr/local/share/tla2tools.jar",
        "/opt/homebrew/share/tla2tools.jar",
    ]
    for c in candidates:
        if c and os.path.isfile(c):
            return c
    return None


def run_tlc(java, jar, spec_file, cfg_file, tmpdir):
    meta = os.path.join(tmpdir, "meta_" + os.path.basename(cfg_file))
    cmd = [
        java,
        "-XX:+UseParallelGC",
        "-cp",
        jar,
        "tlc2.TLC",
        "-workers",
        "auto",
        "-deadlock",
        "-noGenerateSpecTE",
        "-cleanup",
        "-metadir",
        meta,
        "-config",
        cfg_file,
        spec_file,
    ]
    return subprocess.run(cmd, cwd=TLA_DIR, capture_output=True, text=True)


def check_spec(java, jar, name, bug_val, expected_invariant):
    spec = os.path.join(TLA_DIR, f"{name}.tla")
    cfg = os.path.join(TLA_DIR, f"{name}.cfg")
    with tempfile.TemporaryDirectory(prefix=f"phalanx_tlc_{name}_") as tmpdir:
        # 1. Clean model must pass
        res = run_tlc(java, jar, spec, cfg, tmpdir)
        if res.returncode != 0:
            print(f"[tla FAIL] {name}.tla failed clean check:\n{res.stdout}\n{res.stderr}",
                  file=sys.stderr)
            sys.exit(1)
        print(f"[tla] {name}.tla (InjectBug=none): PASS")

        # 2. Break-the-fix model must fail on the expected invariant
        base_cfg = open(cfg, "r", encoding="utf-8").read()
        bug_cfg_text = base_cfg.replace('InjectBug = "none"', f'InjectBug = "{bug_val}"')
        bug_cfg = os.path.join(tmpdir, f"{name}_bug.cfg")
        with open(bug_cfg, "w", encoding="utf-8") as f:
            f.write(bug_cfg_text)

        bug_res = run_tlc(java, jar, spec, bug_cfg, tmpdir)
        combined = bug_res.stdout + "\n" + bug_res.stderr
        if bug_res.returncode == 0 or expected_invariant not in combined:
            print(
                f"[tla FAIL] {name}.tla break-the-fix ({bug_val}) did NOT trigger "
                f"{expected_invariant} (rc={bug_res.returncode}):\n{combined}",
                file=sys.stderr,
            )
            sys.exit(1)
        print(f"[tla] {name}.tla (break-the-fix {bug_val}): caught {expected_invariant} (PASS)")


def main():
    java = find_java()
    jar = find_tla_jar()
    if not java:
        print("[tla FAIL] Java runtime not found (install openjdk@21 or set JAVA_HOME)",
              file=sys.stderr)
        sys.exit(1)
    if not jar:
        print(
            "[tla FAIL] tla2tools.jar not found. Download into .cache/tla/tla2tools.jar "
            "or set TLA2TOOLS_JAR.",
            file=sys.stderr,
        )
        sys.exit(1)

    check_spec(java, jar, "entity_lifecycle", "skip_gen_bump", "NoStaleHandleReuse")
    check_spec(java, jar, "archetype_migration", "skip_relocate", "BijectionInvariant")
    print("[tla] All TLA+ protocol models and break-the-fix counterexamples PASS")


if __name__ == "__main__":
    main()
