PREFIX ?= $(HOME)/.local

.PHONY: all install uninstall test lint check

all:
	@echo "Targets: install, uninstall, test, lint, check"

install:
	./install.sh --prefix "$(PREFIX)"

uninstall:
	./uninstall.sh --prefix "$(PREFIX)"

test:
	./tests/run_tests.sh

lint:
	@bash -n bin/tmlog lib/*/*.sh install.sh uninstall.sh tests/*.sh
	@python3 -m py_compile lib/format/*.py lib/recorder/*.py lib/playback/*.py
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck -x bin/tmlog lib/*/*.sh install.sh uninstall.sh tests/*.sh; \
	fi

check: lint test
