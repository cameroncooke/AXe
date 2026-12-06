.PHONY: help build test release-check smoke e2e e2e-devices bench-quick cleanup clean

help:
	@echo "Common AXe commands"
	@echo "  make build        Build AXe (rebuilds IDBKit frameworks only when they changed)"
	@echo "  make test         Run default tests (non-E2E)"
	@echo "  make release-check  Quick release checks in one run: changelog, scripts, skill, readiness log, packaging, unit tests"
	@echo "  make smoke        Fast regression check (about 8 min): every command, plain and --agent, on the"
	@echo "                   iPhone, iPad and Duo simulators and through AXe Mirror; DEVICE=<udid> adds a device"
	@echo "  make e2e          Run the whole E2E suite on dedicated iPhone, iPad and iPhone Duo simulators"
	@echo "  make e2e-devices  Opt-in E2E checks on connected physical iPhones and iPads; fails if none are paired"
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

smoke:
	scripts/smoke.py $(foreach udid,$(DEVICE),--device $(udid))

e2e:
	scripts/run-e2e.sh

e2e-devices:
	scripts/run-e2e-devices.sh

bench-quick:
	scripts/run-bench-quick.sh

cleanup:
	scripts/e2e_cleanup.py $(if $(DRY_RUN),--dry-run) $(if $(ALL),--all)

clean:
	swift package clean
