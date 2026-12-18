---
name: mobile-build-cache
description: >-
  Speed up iOS, Android and React Native/Expo builds locally and in CI with caches that survive between builds: Xcode 26+ compilation cache (CAS) and Xcode 27+ prefix mapping for parallel worktrees, ccache for CocoaPods and Android NDK/CMake (including precompiled headers), Gradle build cache, and a persistent Metro cache for the JS bundle phase. Use when a mobile build or CI archive is slow, when setting up multi-worktree or CI caching, when CAS or ccache hit rates are low, or when measuring which build step owns the time.
---

# Mobile Build Cache

One cache per layer, each persistent across builds and shared across worktrees/runners on the same host.

| Layer | Cache | Reference |
|---|---|---|
| Swift / ObjC / C (Xcode targets) | Xcode CAS (`COMPILATION_CACHE_*`), prefix mapping | [xcode.md](./references/xcode.md), [xcode-snippets.md](./references/xcode-snippets.md) |
| C/C++ in Pods | ccache (`USE_CCACHE=1`) | [ccache.md](./references/ccache.md) |
| Android C++ (NDK, CMake) | ccache via CMake launchers | [ccache.md](./references/ccache.md) |
| Kotlin / Java / dex / R8 | Gradle `--build-cache` | [ccache.md](./references/ccache.md) |
| RN/Expo JS bundle | Metro `FileStore` cache | [metro.md](./references/metro.md) |

## Workflow

1. Measure first: per-step times with start offsets.
   - iOS: XCLogParser on the `.xcactivitylog` ([xcode-snippets.md](./references/xcode-snippets.md) §7).
   - Android: Gradle total + `ccache --show-stats --verbose`.
2. Find the critical path: the step that ends last. Summed step totals overlap and mislead.
3. Fix the layer that owns that step only; read its reference.
4. Cache dirs: persistent, outside `$RUNNER_TEMP`, size-bounded (CAS `25G`, ccache `10G`).
5. Zero stats before the build, print stats after, keep the timing step non-fatal.
6. Judge the second build after a change: the first one fills the cache.
7. Corrupt cache → fix the writer (atomic writes), never wipe the cache every build.

## Cross-Layer Traps

- `asc xcode archive` / `xcodebuild -quiet`: `-showBuildTimingSummary` prints nothing.
- RN/Expo Release: native targets finish early; the bundle script phase is the critical path once CAS/ccache are warm.
- ccache "Could not use precompiled header" → `CCACHE_PCH_EXTSUM=true` + PCH sloppiness ([ccache.md](./references/ccache.md)).
- Cache proofs across runners: run in the real runner work paths; `/tmp` scratch paths change base dirs and miss.
- Prefix mapping off for Release archives that upload dSYMs and on Xcode 27.0.
