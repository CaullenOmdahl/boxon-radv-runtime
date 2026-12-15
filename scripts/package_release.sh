#!/usr/bin/env bash
set -euo pipefail

VERSION=""
SOURCE_DIR="${HOME}/.local/share/boxon-proton/proton-custom"
OUT_DIR="$(pwd)/dist"

usage() {
  cat <<'EOF'
Usage: package_release.sh --version <tag> [--source <proton-custom-dir>] [--out <out-dir>]

Packages a self-contained, dereferenced Linux x86_64 Boxon RADV Proton runtime
tarball (boxon-radv-runtime-linux-x86_64.tar.gz) and SHA256SUMS.txt manifest.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) VERSION="${2:-}"; shift 2 ;;
    --source) SOURCE_DIR="${2:-}"; shift 2 ;;
    --out) OUT_DIR="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ -z "$VERSION" ]]; then
  echo "Error: --version is required (e.g. v0.1.0-r24)" >&2
  exit 2
fi

if [[ ! -d "$SOURCE_DIR" ]]; then
  echo "Error: source directory not found: $SOURCE_DIR" >&2
  exit 1
fi

for req in \
  "proton" \
  "files/bin/wine" \
  "files/bin/wineserver" \
  "files/lib/wine/x86_64-unix/ntdll.so"; do
  if [[ ! -e "$SOURCE_DIR/$req" ]]; then
    echo "Error: required runtime file missing: $SOURCE_DIR/$req" >&2
    exit 1
  fi
done

STAGE_ROOT="$(mktemp -d /tmp/boxon-radv-runtime-stage.XXXXXX)"
trap 'rm -rf "$STAGE_ROOT"' EXIT

STAGE_DIR="$STAGE_ROOT/proton-custom"
mkdir -p "$STAGE_DIR" "$OUT_DIR"

echo "==> Staging dereferenced runtime from $SOURCE_DIR"
tar -C "$SOURCE_DIR" \
  --dereference \
  --exclude='__pycache__' \
  --exclude='*.pyc' \
  -cf - . | tar -C "$STAGE_DIR" -xf -

printf '%s\n' "$VERSION" > "$STAGE_DIR/boxon-runtime-version.txt"

echo "==> Verifying staged runtime integrity"
if find "$STAGE_DIR" -type l | grep -q .; then
  echo "Error: staged runtime still contains symlinks:" >&2
  find "$STAGE_DIR" -type l | head -n 20 >&2
  exit 1
fi

for req in \
  "proton" \
  "boxon-runtime-version.txt" \
  "files/bin/wine" \
  "files/bin/wineserver" \
  "files/lib/wine/x86_64-unix/ntdll.so"; do
  if [[ ! -f "$STAGE_DIR/$req" ]]; then
    echo "Error: staged runtime missing required file: $req" >&2
    exit 1
  fi
done

TARBALL_NAME="boxon-radv-runtime-linux-x86_64.tar.gz"
TARBALL_PATH="$OUT_DIR/$TARBALL_NAME"

echo "==> Compressing $TARBALL_PATH"
if command -v pigz >/dev/null 2>&1; then
  tar -C "$STAGE_ROOT" -cf - proton-custom | pigz -6 > "$TARBALL_PATH"
else
  tar -C "$STAGE_ROOT" -czf "$TARBALL_PATH" proton-custom
fi

echo "==> Writing SHA256SUMS.txt"
(
  cd "$OUT_DIR"
  sha256sum "$TARBALL_NAME" > SHA256SUMS.txt
  sha256sum -c SHA256SUMS.txt
)

ls -lh "$TARBALL_PATH" "$OUT_DIR/SHA256SUMS.txt"
