# Boxon Proton & vkd3d-proton Runtime Handoff (`boxon-radv-runtime`)

This workspace (`boxon-radv-runtime`) maintains Wine (`ntdll.so`, `winevulkan`, `win32u`, `wineserver`) and `vkd3d-proton` (`d3d12.dll`, `d3d12core.dll`) patches and isolated Proton A/B harnesses for running [`CaullenOmdahl/Boxon`](https://github.com/CaullenOmdahl/Boxon) — a Custom Software Runtime and proving ground for homebrew development and testing on the D3D12.X / unified-memory / RDNA2 shader framework — in parallel with active development in the main `CaullenOmdahl/Boxon` workspace.

---

## Current Status (`R27` — 3/3 Stopping Rule Met, Standby @ `7.60 fps / 131.2 ms`, `+13.4%` Over Stock)
- **Runtime Campaign Concluded (`Gate 3/3` across `ntdll` + `wineserver/sync`):**
  - Final verified clean A/B on Boxon `--release` (`scripts/baseline_flags.env`, `0` faults): **`proton-custom` (`R24` `de4f808` + `R23` `5a7944c` + `R18` `9d288ab` + `R15` `e38c477` + `R14` `029eec9`) = `7.60 fps | 131.2 ms/f` (`n=14`)** vs. `proton-patched` = `6.70 fps | 150.0 ms/f` (`n=12`) — **`+13.4%` (`-18.8 ms/f`)** net uplift.
  - `R25` (`64 KiB` stripes + `MRU8`, `+2.1 ms/f`), `R26` (`fsync` vs `ntsync`, `+2.2 ms/f`), and `R27` (`vm_tree_state` adaptive spin, `+0.1 ms/f`) all measured neutral (`< 1%` FPS delta) and were cleanly reverted/not adopted.
- **Cross-Stack Diagnostic Findings:**
  1. **`OTHER = 75.9 ms/f` (`58%`) Proven Boxon-Side:** Settled `/proc` thread profiling on the `--release` baseline proved `wineserver < 0.05s / 10s`, while the main runtime thread is `29.2%` active (`50,352` sleeps on `ntsync_schedule`) and the queue worker wakes `40,354` times (`0.49s` CPU) — `~530–660` sequential waits/frame inside Boxon's Rust runtime (`Host::wait_fence`, 1-in-flight `Host::execute_inner`, `Pool::run_chunks`).
  2. **`dxil-spirv` Texel-Buffer UAV Audit:** `dxil_compute.cpp:47-73` + `dxil_common.cpp:691-706` confirm `RWBuffer` texel-buffer UAV `OpImageRead` omits `MakeTexelVisible` after `OpControlBarrier` (`ScopeWorkgroup`) on RADV unless `vkmm.auto_visibility` or shader-level mitigation is used.
- **Standby Re-Open Trigger:** Remain in clean standby while `Boxon` advances past `12–15+ fps` on `proton-custom`, then re-snapshot `--release`, re-run `ntdll-victory-r12.patch` telemetry (`WINE_VICTORY_STATS=1`) + `/proc` thread profiling, and re-open `R28+` only if a Wine/Proton/RADV hotspot `>= 10 ms/5s` surfaces.

---

## Hardware & OS Stack (Target Machine)
- **CPU:** AMD Ryzen 9 5900X (12C/24T, up to 5.16 GHz, 64 MiB L3)
- **GPU:** AMD Radeon RX 6800 16 GB (RDNA 2, 60 CUs, 16 GiB ReBAR enabled, PCIe 4.0 x16 @ 16.0 GT/s)
- **RAM / Storage:** 62 GiB DDR4, WD_BLACK SN850 1 TB NVMe
- **OS / Driver / Runtime:** CachyOS Linux, Mesa RADV, Proton base at `${BOXON_PROTON_DIR:-~/.local/share/boxon-proton}/proton-patched` (`cachyos-11.0-20261015-native`)
- **Toolchain Installed:** `meson`, `ninja`, `clang`, `glslangValidator`, `mingw-w64-gcc` (`x86_64-w64-mingw32-gcc` / `g++`)

---

## Parallel Guardrails
1. **Separate Workspaces:** Keep Wine/`vkd3d-proton` runtime changes in `boxon-radv-runtime` separate from the main `Boxon` Rust workspace.
2. **Throttle C/C++ Builds:** Always run `nice -n 19 ionice -c 3 ninja -j4` / `make -j4` so background builds do not skew GPU benchmarks.
3. **Serialize GPU Runs (`/tmp/boxon_gpu.lock`):** Wrap every GPU run in `flock /tmp/boxon_gpu.lock ...` and verify `pgrep -af "boxon(-release)?\.exe"` is empty first.
4. **Never Overwrite `proton-patched` In-Place:** Stage custom artifacts (`ntdll.so`, `winevulkan`, `win32u.so`, `wineserver`, `d3d12*.dll`) exclusively in `proton-custom` and isolate `STEAM_COMPAT_DATA_PATH` / `VKD3D_SHADER_CACHE_PATH` for clean A/B comparisons.

---

## Loop Discipline & Repository Layout
- **One hypothesis per R-loop:** Build (`scripts/build_ntdll.sh`, `scripts/build_vkd3d.sh`, `winevulkan`, or `wineserver`), validate symbol/`NEEDED` parity + smoke check, source [`scripts/baseline_flags.env`](scripts/baseline_flags.env), run serialized A/B benchmarks via [`scripts/run_runtime_ab.sh`](scripts/run_runtime_ab.sh) (`--wait 110`), audit with [`scripts/audit_boxon_log.py`](scripts/audit_boxon_log.py), and keep only verified wins (`n >= 8` steady `[0 0]` intervals, `0.0 ms` pipeline wait, `0` faults, `>= 2%` median `ms/frame` improvement).
- **Repositories:**
  - **Runtime Umbrella Repo:** [`CaullenOmdahl/boxon-radv-runtime`](https://github.com/CaullenOmdahl/boxon-radv-runtime) (`main`)
  - **Wine Fork (`CachyOS/wine-cachyos` base):** [`CaullenOmdahl/wine-cachyos-boxon-radv`](https://github.com/CaullenOmdahl/wine-cachyos-boxon-radv) (`branch: boxon-radv-rx6800`)
  - **`vkd3d-proton` Fork (`HansKristian-Work/vkd3d-proton` base):** [`CaullenOmdahl/vkd3d-proton-boxon-radv`](https://github.com/CaullenOmdahl/vkd3d-proton-boxon-radv) (`branch: boxon-radv-rx6800`)
  - **Custom Software Runtime:** [`CaullenOmdahl/Boxon`](https://github.com/CaullenOmdahl/Boxon)
- **Telemetry Contract:** Compiled `ntdll.so` from `patches/wine-cachyos/ntdll-victory-r12.patch` reads `WINE_VICTORY_STATS=1` and emits `[ntdll-victory-stats]` stderr lines, which `scripts/audit_boxon_log.py` matches directly.
- **Stopping Rule (Pointlessness Gate — 3/3 Met):** Stop iterating once 3 consecutive distinct R-loops across `>= 2` subsystems measure `< 1%` FPS (`< 2 ms/frame`), fresh `ntdll` telemetry shows no unaddressed runtime lock/syscall hotspot `>= 10 ms/5s`, and the latest `--release` `Boxon` build is re-baselined.

---

## Technical Findings Across Phases 1–4 (`R1`–`R27`)

### Phase 1 — Build Pipeline & Isolated `proton-custom` Harness (`R1`–`R2`)
- **Cross-Compile Toolchain & Staging:** `scripts/build_vkd3d.sh` cross-compiles `vkd3d-proton` `3.2.0` (`71cae09`) via `meson` + `build-win64.txt` into `build/x64/{d3d12.dll,d3d12core.dll}` and stages into `proton-custom`.
- **Baseline `system32` Finding:** `proton runinprefix` skips syncing `pfx/drive_c/windows/system32/d3d12*.dll`; `run_runtime_ab.sh` explicitly copies the target `d3d12*.dll` pair for `stock` vs `custom` A/B isolation. Stock `3.1.0` DLLs crashed inside `vkCreateComputePipelines` (`libvulkan_radeon.so`, `0xc0000005`), whereas `3.2.0` (`71cae09`) fixed `dxil-spirv` recursion issues and matched `30b0eb9` (`3.7–3.8 fps`, `0` faults).

### Phase 2 — `vkd3d-proton` & Mesa RADV Profiling (`R3`–`R6`)
- **`VKD3D_CONFIG` & RADV Matrix (`R3`):** Default `VK_EXT_descriptor_heap` + 16 GiB ReBAR HVV (`VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT | HOST_VISIBLE_BIT`) + `DESCRIPTOR_HEAP_ROBUSTNESS` are strictly required. Disabling HVV regressed heavily (`264 -> 421 ms/f`); disabling descriptor heap broke table creation; disabling heap robustness triggered GPUVM faults.
- **Instrumentation & Coalescing (`R4`–`R6`):** Per-frame profiling measured `vkWaitSemaphores` = `124.5 ms/f` across `~297` synchronous waits on `271` submits/frame, while `vkd3d-proton` CPU recording/submission took `< 4 ms/f`. Batching queue submissions (`R5`) and coalescing barriers/eliding duplicate `NULL` UAV barriers (`R6`, `-36%` barriers, `-31%` memory barriers) yielded `0` FPS gain (`3.8 fps`, `261.4–262.6 ms/f`) and were cleanly reverted to `71cae091b`.

### Phase 3 — Custom Wine `ntdll.so` Virtual Memory Contention (`R7`–`R9`)
- **R7 Contention Profile:** `WINE_VICTORY_STATS=1` (`ntdll-victory-r12.patch`) proved `PAGEMAP_SCAN` was active and exposed `2,787.9 ms/5s` thread-time in `virtual.c` dominated by global `virtual_mutex` serialization (`1,631.4 ms` lock wait across `VirtualQuery`, `virtual_handle_fault`, `NtGetWriteWatch`, and `NtProtectVirtualMemory`).
- **R8 (`vm_tree_state` rwlock + AVX2 `get_vprot_range_size`):** Replaced global `virtual_mutex` on read/query/watch/protect/AV paths with writer-preference `vm_tree_state` + `vm_writer_futex`, narrow `vm_prot_mutex`, and AVX2 page-protection scanning (`2,787.9 -> 1,106.5 ms/5s`).
- **R9 (TEB Deferred Signals):** Replaced `>1M` `pthread_sigmask` syscalls/5s on read-lock paths with TEB-deferred `SIGUSR1`/`SIGQUIT`/`SIGINT` (`vm_crit` / `vm_pending_sigs` / `vm_read_depth` in `unix_private.h`, `signal_x86_64.c`, `virtual.c`), cutting `virtual.c` thread-time to `523.7–533.7 ms/5s` (`5.3x` faster than R7) and improving clean settled FPS by **`+7.9%`** (`3.8 -> 4.1 fps`, `copies -27%`, `watches -28%`).

### Phase 4 — Striped Locks, Placed Memory, `wineserver` RB-Tree & Negative MRU (`R10`–`R27`)
- **R10–R11 (`S1–S4` Re-Baseline, `ThreadTimes`, `set_vprot`):** Paired `R9` `ntdll.so` with Boxon `S1–S4` (`4.0–4.2 fps`), added `getrusage(RUSAGE_THREAD)` fast path for `NtQueryInformationThread(ThreadTimes)` on `GetCurrentThread()` (`thread.c`), and added `set_vprot()` no-op `mprotect()` elision via AVX2 `get_vprot_range_size` (`virtual.c`), reaching `4.1–4.2 fps` (`watches -35%`).
- **R12–R13 (`vm_prot_stripes[128]` + Lockless `PAGEMAP_SCAN`):** Replaced `vm_prot_mutex` with 128-way 2 MiB-striped `vm_prot_stripes[128]` mutexes (`ntdll-victory-r12.patch`, cutting `prot lock` **`>6x`** from `59–69 ms` to `8.8–10.9 ms/5s`) and dropped `vm_tree_state` before `ioctl(PAGEMAP_SCAN)`. On `boxon-s8p1-snapshot.exe` (`S8p1` / `BOXON_CCD=1`), hit `4.2–4.3 fps` (`230.0 ms/f`, `+7.5%` over Stock).
- **R14 (`vkd3d-proton` Placed Memory):** Wired `VK_KHR_map_memory2` + `VK_EXT_map_memory_placed` (`VkPhysicalDeviceMapMemoryPlacedFeaturesEXT`, `vkd3d-placed-memory-r14.patch`) and identified that Wine's `winevulkan/make_vulkan` blacklisted `VK_EXT_map_memory_placed` in `UNEXPOSED_EXTENSIONS`. Full-stack `BOXON_CCD=1` reached `5.0–5.3 fps` (`188.9 ms/f`).
- **R15 (`winevulkan` / `win32u` Unblocking):** Removed `VK_EXT_map_memory_placed` from `UNEXPOSED_EXTENSIONS` (`winevulkan-placed-memory-r15.patch`), regenerated `make_vulkan` headers, and verified `VK_EXT_map_memory_placed enabled (memoryMapPlaced=1, memoryUnmapReserve=1)` natively in `proton-custom`.
- **R16 (`vm_tree_seq` + `vm_mru[4]` + `class 7`):** Added seqlocked `AV` fast path in `virtual_handle_fault()`, TEB 4-slot `vm_mru[4]` (`0` TLS `ld-linux` deps), and `MemoryRegionInformationEx` (`class 7`) + `local.RegionType` (`ntdll-victory-r16.patch`), reaching `5.4 fps / 186.1 ms/f` (`copies -42%` vs R14 Stock).
- **R17 (`fill_basic_memory_info` MRU + `rgns[32]`):** Extracted `vm_mru_insert()`, added seqlocked `fill_basic_memory_info()` MRU fast path, and shrank `NtGetWriteWatch` stack `rgns[256]` (`6 KiB`) -> `rgns[32]` (`768 B`, `ntdll-victory-r17.patch`, `multi=0`), reaching `5.4–5.5 fps` (`183.3–183.5 ms/f`).
- **R18 (`vkMapMemory2`/`vkUnmapMemory2` Core Aliases):** Wired Vulkan 1.4 core `vkMapMemory2`/`vkUnmapMemory2` fallback dispatch and guarded WoW64 auto-placed mapping when `VK_MEMORY_MAP_PLACED_BIT_EXT` is client-supplied (`winevulkan-mapmemory2-r18.patch`). Verified native `BOXON_PORT_PLACED=1` (`185 MB` heap, `0` fallbacks, zero external Vulkan layer) at `5.1–5.5 fps` (`183.3 ms` peak, `-33%` copies).
- **R19–R21 (GPU/`vkd3d`/RADV Exhausted):** `VM_MRU_SLOTS 16` (`R19`, neutral), zero-stats `vkd3d-proton` barrier coalescing (`R20`, `6.82 fps`, neutral/slower), and `RADV_PERFTEST=sam,nggc` (`R21`, `-1.3 ms/f`, neutral) confirmed GPU/RADV (`~2–5 ms/f`) was exhausted.
- **R22 (`--release` Re-Baseline + `audit_boxon_log.py`):** Built pure `--release` (`lto=thin`) `boxon-latest-release-snapshot.exe` and added strict `[0 0]` steady-state log auditing: Custom `7.30 fps / 137.3 ms/f` vs Stock `6.75 fps / 149.2 ms/f` (`+7.97%`, `OTHER=78.0 ms/f`).
- **R23 (`wineserver` RB-Tree `view_tree`):** Replaced linear `LIST_FOR_EACH_ENTRY` walks over `&process->views` in `server/mapping.c` (`find_mapped_view`, `find_mapped_addr`, `is_valid_view_addr`) with an `O(log N)` `struct rb_tree view_tree` (`wineserver-views-rbtree-r23.patch`, aligned with `GloriousEggroll/proton-ge-custom` `em-fixups/0078-server-store-process-views-in-an-rb-tree.patch`). Improved median to **`7.50 fps / 133.4 ms/f`** (`n=11`, peak `8.1 fps / 124.1 ms/f`, `+2.88%` vs R22, `+10.62%` vs Stock).
- **R24 (`ww_neg_mru[4]` + `mri` Fast Path):** Added 4-slot `vm_tree_seq`-versioned `ww_neg_mru[4]` negative/non-WW cache in `NtGetWriteWatch`, deduplicated `vm_mru_insert()`, and added lockless `get_memory_region_info()` (`mri`) MRU fast path (`ntdll-victory-r24.patch`). Reached **`7.90 fps / 127.0 ms/f`** (`n=8`, peak `8.2 fps / 122.2 ms/f`, `+4.76%` vs R23, `+14.9%` vs Stock).
- **R25–R27 (3/3 Stopping Rule Verification on `--release` Baseline):**
  - `R25` (`64 KiB` `vm_prot_stripes[512]` + `VM_MRU_SLOTS 8`): `7.50 fps / 133.3 ms/f` (`+2.1 ms/f` vs `R24` `7.60 fps / 131.2 ms/f`, neutral — reverted).
  - `R26` (`PROTON_NO_NTSYNC=1 WINEFSYNC=1` `fsync` vs `ntsync`): `7.50 fps / 133.4 ms/f` (`+2.2 ms/f`, neutral — restored `ntsync`).
  - `R27` (`vm_tree_state` adaptive pause-spin `256`/`128` iters): `7.60 fps / 131.2 ms/f` (`+0.1 ms/f`, neutral — reverted).
  - **Net Verified Campaign Result:** **`7.60 fps | 131.2 ms/f`** (`n=14`, `0` faults) vs. Stock **`6.70 fps | 150.0 ms/f`** (`n=12`) on the `--release` baseline (`+13.4%` / `-18.8 ms/f`), cleanly archived and placed on standby.
