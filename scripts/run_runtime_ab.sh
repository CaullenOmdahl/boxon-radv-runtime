#!/usr/bin/env bash
set -euo pipefail

ORIG_ARGS=("$@")
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LAUNCH_ENV="${XDG_CONFIG_HOME:-$HOME/.config}/boxon/launch.env"
if [ -f "$LAUNCH_ENV" ]; then
  # shellcheck source=/dev/null
  source "$LAUNCH_ENV"
fi
MODE=""
EXE=""
LOG=""
TITLE_DIR=""
TITLE_EXE_ARG=""
WORKLOAD_WAIT=45
REFRESH_PREFIX=0
WARM=0

while [ $# -gt 0 ]; do
  case "$1" in
    --mode)
      MODE="${2:?missing --mode value}"
      shift 2
      ;;
    --exe)
      EXE="${2:?missing --exe value}"
      shift 2
      ;;
    --log)
      LOG="${2:?missing --log value}"
      shift 2
      ;;
    --title-dir)
      TITLE_DIR="${2:?missing --title-dir value}"
      shift 2
      ;;
    --title-exe)
      TITLE_EXE_ARG="${2:?missing --title-exe value}"
      shift 2
      ;;
    --wait)
      WORKLOAD_WAIT="${2:?missing --wait value}"
      shift 2
      ;;
    --refresh-prefix)
      REFRESH_PREFIX=1
      shift
      ;;
    --warm)
      WARM=1
      shift
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

if [ -z "$MODE" ] || [ -z "$EXE" ] || [ -z "$LOG" ]; then
  echo "Usage: $0 --mode stock|custom --exe <path> --log <path> [--title-exe <win_path>] [--title-dir <win_path>] [--wait 45] [--refresh-prefix] [--warm]" >&2
  exit 1
fi

if [ ! -f "$EXE" ]; then
  echo "Executable not found: $EXE" >&2
  exit 1
fi

TITLE_EXE="${TITLE_EXE_ARG:-${BOXON_TITLE_EXE:-}}"
TITLE_DIR="${TITLE_DIR:-${BOXON_TITLE_DIR_WIN:-}}"
if [ -z "$TITLE_DIR" ] && [ -n "$TITLE_EXE" ] && [[ "$TITLE_EXE" == *\\* ]]; then
  TITLE_DIR="${TITLE_EXE%\\*}"
fi
if [ -z "$TITLE_EXE" ]; then
  echo "Missing target executable: pass --title-exe <win_path> or set BOXON_TITLE_EXE (e.g. in ~/.config/boxon/launch.env)" >&2
  exit 1
fi
if [ -z "$TITLE_DIR" ]; then
  echo "Missing target directory: pass --title-dir <win_path>, set BOXON_TITLE_DIR_WIN, or include a directory in --title-exe" >&2
  exit 1
fi

# Deadlock-free self-locking on /tmp/boxon_gpu.lock (no-op if caller already holds flock)
if [ -z "${BOXON_GPU_LOCK_HELD:-}" ]; then
  if ! python3 -c '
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
    export BOXON_GPU_LOCK_HELD=1
    exec flock /tmp/boxon_gpu.lock "$0" "${ORIG_ARGS[@]}"
  fi
  export BOXON_GPU_LOCK_HELD=1
fi

# Strict GPU collision guard: never launch while any boxon.exe / boxon-release.exe is running
if python3 -c '
import os, subprocess, sys
out = subprocess.check_output(["ps", "-eo", "pid=,ppid=,comm=,args="], text=True)
self_pids = {str(os.getpid()), str(os.getppid())}
hits = []
for line in out.splitlines():
    parts = line.strip().split(None, 3)
    if len(parts) < 4:
        continue
    pid, ppid, comm, args = parts
    if pid in self_pids or comm in ("bash", "sh", "zsh", "dash", "ps", "python3", "flock"):
        continue
    if "run_boxon_loop.py" in args or "run_runtime_ab.sh" in args:
        continue
    low_args = args.lower()
    low_comm = comm.lower()
    if "boxon.exe" in low_args or "boxon.exe" in low_comm or "boxon-release.exe" in low_args or "boxon-release.exe" in low_comm:
        hits.append(line.strip())
if hits:
    print("\n".join(hits))
    sys.exit(0)
sys.exit(1)
'; then
  echo "ABORT: boxon.exe / boxon-release.exe is already running" >&2
  exit 2
fi

BASE_BP="${BOXON_PROTON_DIR:-$HOME/.local/share/boxon-proton}"
case "$MODE" in
  stock)
    PROTON_DIR="$BASE_BP/proton-patched"
    COMPAT_DIR="${BOXON_STOCK_COMPAT_DIR:-$HOME/.local/share/boxon-proton-stock}"
    ;;
  custom)
    PROTON_DIR="$BASE_BP/proton-custom"
    COMPAT_DIR="${BOXON_CUSTOM_COMPAT_DIR:-$HOME/.local/share/boxon-proton-custom}"
    ;;
  *)
    echo "Invalid --mode '$MODE' (expected stock or custom)" >&2
    exit 1
    ;;
esac

if [ "$REFRESH_PREFIX" -eq 1 ] || [ ! -d "$COMPAT_DIR/pfx" ]; then
  echo "Initializing isolated compat dir ($MODE): $COMPAT_DIR"
  rm -rf "$COMPAT_DIR"
  mkdir -p "$COMPAT_DIR/vkd3d-cache"
  cp -a --reflink=auto "$BASE_BP/pfx" "$COMPAT_DIR/pfx"
  for meta in config_info tracked_files upscaler_files version; do
    if [ -e "$BASE_BP/$meta" ]; then
      cp -a --reflink=auto "$BASE_BP/$meta" "$COMPAT_DIR/$meta"
    fi
  done
  if [ "$MODE" = "stock" ] && [ -d "$BASE_BP/vkd3d-cache" ]; then
    cp -a --reflink=auto "$BASE_BP/vkd3d-cache/." "$COMPAT_DIR/vkd3d-cache/"
  fi
fi

mkdir -p "$COMPAT_DIR/vkd3d-cache"

# runinprefix skips Proton's system32 DLL sync; ensure exact target DLLs in system32
SYS32="$COMPAT_DIR/pfx/drive_c/windows/system32"
if [ "$MODE" = "custom" ]; then
  cp -f "$ROOT/build/x64/d3d12.dll" "$ROOT/build/x64/d3d12core.dll" "$SYS32/"
else
  cp -fL \
    "$BASE_BP/pfx/drive_c/windows/system32/d3d12.dll" \
    "$BASE_BP/pfx/drive_c/windows/system32/d3d12core.dll" \
    "$SYS32/"
fi

KEYS_FILE="/tmp/runtime_keys.txt"
: > "$KEYS_FILE"
: > "$LOG"

export STEAM_COMPAT_DATA_PATH="$COMPAT_DIR"
export STEAM_COMPAT_CLIENT_INSTALL_PATH="$COMPAT_DIR"
export SteamAppId=0
export WINEDLLOVERRIDES="d3d12,d3d12core,dxgi,d3dcompiler_47=n"
export VKD3D_SHADER_CACHE_PATH="${VKD3D_SHADER_CACHE_PATH:-$COMPAT_DIR/vkd3d-cache}"
mkdir -p "$VKD3D_SHADER_CACHE_PATH"
export VKD3D_DEBUG="${VKD3D_DEBUG:-info}"
export BOXON_KEYS_FILE='Z:\tmp\runtime_keys.txt'
if [ -f /tmp/boxon_shader_base.exe ] && [ -z "${BOXON_SHADER_BUILD_OF:-}" ]; then
  export BOXON_SHADER_BUILD_OF='Z:\tmp\boxon_shader_base.exe'
fi

# Pin executable basename to boxon.exe so vkd3d-proton always reuses vkd3d-proton.boxon.exe.cache
RUN_EXE="$COMPAT_DIR/boxon.exe"
cp -f --reflink=auto "$EXE" "$RUN_EXE"
chmod +x "$RUN_EXE" 2>/dev/null || true

# Seed stable vkd3d-proton.boxon.exe.cache from newest existing snapshot cache if absent
if [ ! -f "$VKD3D_SHADER_CACHE_PATH/vkd3d-proton.boxon.exe.cache" ]; then
  LATEST_CACHE=$(ls -t "$VKD3D_SHADER_CACHE_PATH"/vkd3d-proton.boxon-*.exe.cache 2>/dev/null | head -n 1 || true)
  if [ -n "$LATEST_CACHE" ]; then
    cp -f --reflink=auto "$LATEST_CACHE" "$VKD3D_SHADER_CACHE_PATH/vkd3d-proton.boxon.exe.cache"
    echo "Seeded vkd3d-proton.boxon.exe.cache from $(basename "$LATEST_CACHE")"
  fi
fi

if [ "$WARM" -eq 1 ]; then
  echo "Offline warming host pipelines via boxon.exe warm --used ($MODE)..."
  "$PROTON_DIR/proton" runinprefix "$RUN_EXE" warm --used "$TITLE_DIR" >"${LOG%.log}_warm.log" 2>&1 || true
  grep -E "^warm:" "${LOG%.log}_warm.log" | tail -n 5 || true
fi

setsid "$PROTON_DIR/proton" runinprefix "$RUN_EXE" run --execute "$TITLE_EXE" >"$LOG" 2>&1 &
PID=$!

cleanup() {
  kill -- -"$PID" 2>/dev/null || true
  sleep 1
  kill -9 -- -"$PID" 2>/dev/null || true
  WINEPREFIX="$COMPAT_DIR/pfx" "$PROTON_DIR/files/bin/wineserver" -k 2>/dev/null || true
}
trap cleanup EXIT

START=$(date +%s)
SENT_ENTER=0
SENT_AT=0
ACTIVE_WORKLOAD_AT=0
GPU_SAMPLES=""

while kill -0 "$PID" 2>/dev/null; do
  NOW=$(date +%s)
  ELAPSED=$((NOW - START))
  if (( ELAPSED > 420 )); then
    echo "TIMEOUT_420S"
    break
  fi

  if (( SENT_ENTER == 0 )); then
    if (( ELAPSED >= 30 )) || grep -qE "\[[89][0-9]{4} [23][0-9]{4}\]" "$LOG" 2>/dev/null; then
      echo "Sending Enter #1 at ${ELAPSED}s"
      echo "Enter" >> "$KEYS_FILE"
      SENT_ENTER=1
      SENT_AT=$NOW
    fi
  elif (( SENT_ENTER == 1 )) && (( NOW - SENT_AT >= 12 )); then
    LAST_LINE=$(tr '\r' '\n' < "$LOG" | grep "fps," | tail -n 1 || true)
    if ! echo "$LAST_LINE" | grep -qE "([89][0-9]{2}|[1-9][0-9]{3}) draws/frame"; then
      echo "Sending Enter #2 at ${ELAPSED}s (last: $LAST_LINE)"
      echo "Enter" >> "$KEYS_FILE"
      SENT_ENTER=2
    fi
  fi

  if (( SENT_ENTER >= 1 && ACTIVE_WORKLOAD_AT == 0 )); then
    ACTIVE_WL=$(python3 -c '
import re, sys
t = open(sys.argv[1], errors="replace").read().replace("\r", "")
t = re.sub(r"\x1b\[[0-9;]*m", "", t)
lines = [l for l in t.splitlines() if "fps," in l]
if len(lines) >= 2:
    parsed = []
    for l in lines[-2:]:
        m = re.search(r"\[(\d+)\s+(\d+)\]\s+([\d.]+)\s+fps,\s+([\d.]+)\s+ms/frame.*?\b(\d+)\s+draws/frame", l)
        if m:
            parsed.append((int(m.group(1)), float(m.group(3)), int(m.group(5))))
    if len(parsed) == 2 and all(b0 < 5000 and fps >= 0.5 and draws >= 1000 for b0, fps, draws in parsed):
        print(1); sys.exit(0)
print(0)
' "$LOG" 2>/dev/null || echo 0)
    if [[ "$ACTIVE_WL" == "1" ]]; then
      ACTIVE_WORKLOAD_AT=$NOW
      echo "Detected active-workload at ${ELAPSED}s"
    fi
  fi

  if (( ACTIVE_WORKLOAD_AT > 0 )); then
    BUSY=$(cat /sys/class/drm/card1/device/gpu_busy_percent 2>/dev/null || echo "?")
    GPU_SAMPLES="$GPU_SAMPLES $BUSY"
    if (( NOW - ACTIVE_WORKLOAD_AT >= WORKLOAD_WAIT )); then
      echo "Finished ${WORKLOAD_WAIT}s active-workload window at ${ELAPSED}s"
      break
    fi
  fi

  sleep 2
done

echo "EXIT_CHECK ELAPSED=$(( $(date +%s) - START ))"
echo "GPU_BUSY_SAMPLES:$GPU_SAMPLES"
echo "--- VKD3D VERSION ---"
echo "ENV VKD3D_CONFIG='${VKD3D_CONFIG:-}' RADV_PERFTEST='${RADV_PERFTEST:-}' VKD3D_SHADER_CACHE_PATH='$VKD3D_SHADER_CACHE_PATH'"
grep -iE 'vkd3d-proton - applicationVersion|vkd3d-proton - build|VKD3D_CONFIG=|VK_EXT_descriptor_heap|vkd3d_memory_info_upload_hvv|Rejecting pipeline library' "$LOG" | head -n 15 || true
echo "--- STEADY-STATE & RAW LOG AUDIT ---"
python3 "$ROOT/scripts/audit_boxon_log.py" "$LOG" || true
echo "--- LAST 20 FPS LINES ---"
python3 -c '
import re, sys
t = open(sys.argv[1], errors="replace").read().replace("\r", "")
t = re.sub(r"\x1b\[[0-9;]*m", "", t)
for l in [x for x in t.splitlines() if "fps," in x][-20:]:
    print(l[:240])
' "$LOG"
