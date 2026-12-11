SHELL := /bin/sh
BIN_DIR ?= $(HOME)/.local/bin
SANDBOX_PREFIX ?= /opt/t3-connect
SANDBOX_BIN ?= /usr/local/bin

SHELL_FILES := bin/sbx-t3-remote tests/test-sbx-t3-remote.sh sandbox/sbx-t3-connect sandbox/setup.sh sandbox/install.sh tests/test-sbx-t3-connect.sh

.PHONY: all test test-remote test-sandbox lint compile install uninstall install-sandbox

all: lint test

test: test-remote test-sandbox

test-remote:
	@tests/test-sbx-t3-remote.sh

test-sandbox:
	@tests/test-sbx-t3-connect.sh

compile:
	@python3 -m py_compile sandbox/dns-shim.py sandbox/relay.py
	@rm -rf sandbox/__pycache__

lint: compile
	@for f in $(SHELL_FILES); do bash -n "$$f"; done
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck -S warning $(SHELL_FILES); \
	else \
		echo "shellcheck not installed; syntax check only"; \
	fi

install:
	@mkdir -p "$(BIN_DIR)"
	@ln -sf "$(CURDIR)/bin/sbx-t3-remote" "$(BIN_DIR)/sbx-t3-remote"
	@printf 'linked %s -> %s\n' "$(BIN_DIR)/sbx-t3-remote" "$(CURDIR)/bin/sbx-t3-remote"

uninstall:
	@rm -f "$(BIN_DIR)/sbx-t3-remote"

install-sandbox:
	@sh sandbox/install.sh --prefix "$(SANDBOX_PREFIX)" --bin "$(SANDBOX_BIN)"
