.PHONY: help build test release-check smoke e2e e2e-devices bench-quick cleanup clean

help:
	@echo "Common AXe commands"
	@echo "  make build        Build AXe (rebuilds IDBKit frameworks only when they changed)"
	@echo "  make test         Run default tests (non-E2E)"
	@echo "  make release-check  Quick release checks in one run: changelog, scripts, skill, readiness log, packaging, unit tests, Intel build"
	@echo "  make smoke        Fast regression check (about 8 min): every command, plain and --agent, on the"
	@echo "                   iPhone, iPad and Duo simulators and through AXe Mirror; DEVICE=<udid> adds a device"
	@echo "  make e2e          Everything in smoke, then the checks in depth and the Swift suites, on the simulators"
	@echo "  make e2e-devices  The same pool on every physical iPhone and iPad that can be tested now; exits 3 if none can"
	@echo "                   For all three: CHECK=\"text\" picks checks by name, FAIL_FAST=1 stops at the first failure"
	@echo "  make bench-quick  Quick A/B timing against a baseline payload (AXE_BENCH_UDID, AXE_BENCH_BASELINE)"
	@echo "  make cleanup      Remove what a stopped smoke or E2E run left: its temporary simulators, processes"
	@echo "                   and folders, and an input quarantine on a test simulator (DRY_RUN=1 only lists;"
	@echo "                   ALL=1 also deletes the dedicated \"AXe E2E\" simulators, which the next run recreates)"
	@echo "  make clean        Clean Swift build artifacts"

build:
	scripts/build.sh frameworks-if-needed
	swift build

test:
	scripts/build.sh frameworks-if-needed
	swift test

release-check:
	scripts/release-check.sh

# One pool of checks and one harness (scripts/e2e.py); the targets differ only in tier and where they run.
# CHECK="text" runs only the checks whose names hold the text, FAIL_FAST=1 stops at the first failure.
E2E_OPTIONS = $(foreach text,$(CHECK),--check "$(text)") $(if $(FAIL_FAST),--fail-fast)

smoke:
	scripts/e2e.py --tier smoke $(foreach udid,$(DEVICE),--device $(udid)) $(E2E_OPTIONS)

e2e:
	scripts/e2e.py --tier e2e $(E2E_OPTIONS)

e2e-devices:
	scripts/e2e.py --tier e2e --only device --devices $(E2E_OPTIONS)

bench-quick:
	scripts/run-bench-quick.sh

cleanup:
	scripts/e2e_cleanup.py $(if $(DRY_RUN),--dry-run) $(if $(ALL),--all)

clean:
	swift package clean
