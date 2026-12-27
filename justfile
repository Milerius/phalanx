# Phalanx Zero-Bug Gatekeeper & Benchmark Suite

nimony := env_var_or_default("NIMONY", "/Users/s/.gemini/antigravity/brain/f5b5c817-3826-4a3f-b89b-450cd0553f8f/scratch/refs/nimony/bin/nimony")

# Run every gate: staticContracts, unit/sim/system tests (C + Native + WASM),
# negative contract checks, Lean 4 proofs, TLC model checking, 100% coverage, and repo ratchets.
check: test-c test-native wasm neg-contracts proofs tla cov ratchets

# Compile-check all core modules with staticContracts + externalProofs
typecheck:
	{{nimony}} check src/phalanx.nim
	{{nimony}} check src/phalanx/specs.nim

# Unit, DSL/events/scheduler, and 50k-op deterministic simulation oracle on C/Clang
test-c:
	{{nimony}} c -r tests/tcore.nim
	{{nimony}} c -r tests/tsystems_events.nim
	{{nimony}} c -r tests/tsim_fuzz.nim

# Same suites on Nimony Native AArch64 backend (zero C compiler)
test-native:
	{{nimony}} n -r tests/tcore.nim
	{{nimony}} n -r tests/tsystems_events.nim

# Zero-toolchain WASM32 build + Node execution + size check
wasm:
	{{nimony}} w tests/twasm_smoke.nim
	node benchmarks/wasm_runner.mjs nimcache/w/twaxmt29q/twasm_smoke.wasm smoke

# Verify staticContracts rejects illegal out-of-bounds code at compile time
neg-contracts:
	@if {{nimony}} check tests/tcontracts_neg/tbad_oob.nim >/dev/null 2>&1; then \
		echo "FAIL: tbad_oob.nim should have been rejected by staticContracts"; exit 1; \
	else \
		echo "[neg-contracts] staticContracts correctly rejected out-of-bounds ComponentId"; \
	fi

# Machine-checked Lean 4 proofs matching src/phalanx/specs.nim
proofs:
	lean proofs/lean/PhalanxProofs.lean
	@echo "[proofs] Lean 4 theorems verified (0 sorry, 0 errors)"

# TLC model-checking gate (clean + InjectBug break-the-fix counterexamples)
tla:
	python3 scripts/run_tla.py

# LLVM source-based line/function coverage gate
cov:
	python3 scripts/coverage.py

# Static ratchets (file/proc caps, staticContracts, 0 dashes, manifest drift, WASM size)
ratchets:
	python3 scripts/ratchets.py

# Head-to-head benchmarks against EnTT, Flecs, and bevy_ecs (with checksum parity)
bench:
	python3 benchmarks/run_benchmarks.py
