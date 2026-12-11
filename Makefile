SHELL := /bin/sh
BIN_DIR ?= $(HOME)/.local/bin

.PHONY: all test test-remote lint install uninstall

all: lint test

test: test-remote

test-remote:
	@tests/test-sbx-t3-remote.sh

lint:
	@for f in bin/sbx-t3-remote tests/test-sbx-t3-remote.sh; do bash -n "$$f"; done
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck bin/sbx-t3-remote tests/test-sbx-t3-remote.sh; \
	else \
		echo "shellcheck not installed; syntax check only"; \
	fi

install:
	@mkdir -p "$(BIN_DIR)"
	@ln -sf "$(CURDIR)/bin/sbx-t3-remote" "$(BIN_DIR)/sbx-t3-remote"
	@printf 'linked %s -> %s\n' "$(BIN_DIR)/sbx-t3-remote" "$(CURDIR)/bin/sbx-t3-remote"

uninstall:
	@rm -f "$(BIN_DIR)/sbx-t3-remote"
