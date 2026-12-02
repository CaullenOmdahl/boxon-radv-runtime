#!/usr/bin/env bash
# Offline shader & host-pipeline warmer for Boxon Custom Software Runtime under Proton (does NOT launch the target binary).
# Stage 1 (optional --dxil): native Linux `boxon translate --cache` (24T CPU RDNA2 -> DXIL)
# Stage 2 (GPU): `boxon.exe warm --used` inside stock or custom Proton prefix -> host-pipelines.bin + vkd3d-proton.boxon.exe.cache
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LAUNCH_ENV="${XDG_CONFIG_HOME:-$HOME/.config}/boxon/launch.env"
if [ -f "$LAUNCH_ENV" ]; then
  # shellcheck source=/dev/null
  source "$LAUNCH_ENV"
fi
MODE="custom"
EXE=""
DO_DXIL=0
TITLE_DIR_LINUX="${BOXON_TITLE_DIR_LINUX:-}"
TITLE_DIR_WIN="${BOXON_TITLE_DIR_WIN:-}"

while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="${2:?}"; shift 2 ;;
    --exe) EXE="${2:?}"; shift 2 ;;
    --title-dir) TITLE_DIR_LINUX="${2:?}"; shift 2 ;;
    --title-dir-win) TITLE_DIR_WIN="${2:?}"; shift 2 ;;
    --dxil) DO_DXIL=1; shift ;;
    *) echo "Usage: $0 [--mode stock|custom] --exe <boxon.exe> [--title-dir <linux_path>] [--title-dir-win <win_path>] [--dxil]" >&2; exit 1 ;;
  esac
done

[ -n "$EXE" ] && [ -f "$EXE" ] || { echo "Missing --exe <boxon.exe>" >&2; exit 1; }

BASE_BP="${BOXON_PROTON_DIR:-$HOME/.local/share/boxon-proton}"
if [ -z "$TITLE_DIR_WIN" ]; then
  echo "Missing Windows target directory: pass --title-dir-win <win_path> or set BOXON_TITLE_DIR_WIN (e.g. in ~/.config/boxon/launch.env)" >&2
  exit 1
fi

case "$MODE" in
  stock)
    PROTON_DIR="$BASE_BP/proton-patched"
    COMPAT_DIR="${BOXON_STOCK_COMPAT_DIR:-$HOME/.local/share/boxon-proton-stock}"
    ;;
  custom)
    PROTON_DIR="$BASE_BP/proton-custom"
    COMPAT_DIR="${BOXON_CUSTOM_COMPAT_DIR:-$HOME/.local/share/boxon-proton-custom}"
    ;;
  *) echo "Invalid --mode '$MODE'" >&2; exit 1 ;;
esac

if [ "$DO_DXIL" -eq 1 ]; then
  if [ -z "$TITLE_DIR_LINUX" ]; then
    echo "Missing Linux target directory: pass --title-dir <linux_path> or set BOXON_TITLE_DIR_LINUX" >&2
    exit 1
  fi
  LINUX_BIN="${BOXON_LINUX_BIN:-$HOME/.cache/cargo-target/boxon-host/release/boxon}"
  if [ -x "$LINUX_BIN" ]; then
    echo "Stage 1: Native Linux DXIL translate --cache..."
    nice -n 19 ionice -c 3 "$LINUX_BIN" translate --cache "$TITLE_DIR_LINUX"
  else
    echo "Skipping --dxil (Linux binary not found at $LINUX_BIN)"
  fi
fi

mkdir -p "$COMPAT_DIR/vkd3d-cache"
SYS32="$COMPAT_DIR/pfx/drive_c/windows/system32"
if [ "$MODE" = "custom" ]; then
  cp -f "$ROOT/build/x64/d3d12.dll" "$ROOT/build/x64/d3d12core.dll" "$SYS32/"
else
  cp -fL "$BASE_BP/pfx/drive_c/windows/system32/d3d12.dll" "$BASE_BP/pfx/drive_c/windows/system32/d3d12core.dll" "$SYS32/"
fi

RUN_EXE="$COMPAT_DIR/boxon.exe"
cp -f --reflink=auto "$EXE" "$RUN_EXE"
chmod +x "$RUN_EXE" 2>/dev/null || true

export STEAM_COMPAT_DATA_PATH="$COMPAT_DIR"
export STEAM_COMPAT_CLIENT_INSTALL_PATH="$COMPAT_DIR"
export SteamAppId=0
export WINEDLLOVERRIDES="d3d12,d3d12core,dxgi,d3dcompiler_47=n"
export VKD3D_SHADER_CACHE_PATH="${VKD3D_SHADER_CACHE_PATH:-$COMPAT_DIR/vkd3d-cache}"
export VKD3D_DEBUG="${VKD3D_DEBUG:-info}"

echo "Stage 2: Offline host-pipeline warm ($MODE) via $RUN_EXE warm --used ..."
if [ -n "${BOXON_GPU_LOCK_HELD:-}" ] || python3 -c '
import os, pathlib, sys
pid = os.getppid()
while pid > 1:
    try:
        cmd = pathlib.Path(f"/proc/{pid}/cmdline").read_bytes().replace(b"\x00", b" ").decode(errors="ignore")
        if "flock" in cmd and "/tmp/boxon_gpu.lock" in cmd:
            sys.exit(0)
        stat = pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
        pid = int(stat[1])
    except Exception:
        break
sys.exit(1)
'; then
  "$PROTON_DIR/proton" runinprefix "$RUN_EXE" warm --used "$TITLE_DIR_WIN"
else
  BOXON_GPU_LOCK_HELD=1 flock /tmp/boxon_gpu.lock "$PROTON_DIR/proton" runinprefix "$RUN_EXE" warm --used "$TITLE_DIR_WIN"
fi
