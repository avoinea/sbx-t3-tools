#!/bin/sh
# Install the in-sandbox half: the files land in a prefix and the entrypoint is
# linked into a bin directory. Run as root inside the sandbox, or with --prefix
# and --bin pointed at directories you can write.
set -eu

# shellcheck disable=SC1007
SRC=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
PREFIX=/opt/t3-connect
BIN=/usr/local/bin

usage() {
  cat <<'EOF'
Usage: install.sh [--prefix DIR] [--bin DIR]

  --prefix DIR   where the helpers are installed (default: /opt/t3-connect)
  --bin DIR      where sbx-t3-connect is linked (default: /usr/local/bin)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --prefix)
      [ $# -ge 2 ] || { usage; exit 2; }
      PREFIX=$2
      shift 2
      ;;
    --bin)
      [ $# -ge 2 ] || { usage; exit 2; }
      BIN=$2
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'unknown option: %s\n' "$1" >&2
      usage
      exit 2
      ;;
  esac
done

mkdir -p "$PREFIX" "$BIN"
install -m 0755 "$SRC/sbx-t3-connect" "$PREFIX/sbx-t3-connect"
install -m 0755 "$SRC/setup.sh" "$PREFIX/setup.sh"
install -m 0644 "$SRC/dns-shim.py" "$PREFIX/dns-shim.py"
install -m 0644 "$SRC/relay.py" "$PREFIX/relay.py"
ln -sf "$PREFIX/sbx-t3-connect" "$BIN/sbx-t3-connect"

printf 'installed %s, linked %s\n' "$PREFIX" "$BIN/sbx-t3-connect"
