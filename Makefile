SHELL := /usr/bin/env bash

.PHONY: build verify-build check syntax shellcheck test

build:
	@bash tools/build.sh

verify-build:
	@bash tools/build.sh --check

check: verify-build syntax shellcheck test

syntax:
	@bash -n distro_upgrade.sh
	@bash -n debian_upgrade.sh
	@bash -n tools/build.sh
	@for file in src/*.sh scripts/*.sh tests/*.sh; do bash -n "$$file"; done

shellcheck:
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck -x distro_upgrade.sh debian_upgrade.sh tools/build.sh tests/*.sh; \
	else \
		echo "shellcheck not installed; skipping static analysis"; \
	fi

test:
	@bash tests/smoke.sh
	@if [[ -f tests/unit.sh ]]; then bash tests/unit.sh; fi
