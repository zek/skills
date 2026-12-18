---
name: build-speed
description: >-
  Make app builds and CI fast, on a developer Mac with many parallel git worktrees and on CI runners. Covers Xcode 26+ compilation cache (CAS) and Xcode 27+ prefix mapping, ccache for CocoaPods and Android NDK/CMake (precompiled headers included), Gradle build cache, a persistent Metro cache for the React Native/Expo bundle phase, seeding Pods and skipping native builds in worktrees, and CI tests and type checks (affected tests, task cache, slow tests, worker pools). Use when a local or CI build, archive, test run or type check is slow, when setting up worktree or CI caching, or when cache hit rates are low.
---

# Build Speed

## Workflow

1. Measure: per-step times with start offsets ([xcode-snippets.md](./references/xcode-snippets.md) §7 for Xcode; Gradle total + `ccache --show-stats --verbose`; test reporter per-file durations).
2. Critical path = the step that ends last. Summed step totals overlap and mislead.
3. Fix only the layer that owns that step (table below).
4. Cache dirs: persistent, outside `$RUNNER_TEMP`, shared per host, size-bounded (CAS `25G`, ccache `10G`).
5. Zero stats before, print stats after; timing steps non-fatal.
6. Judge the second run: the first fills the cache. A/B gain → rerun with the order swapped.
7. Corrupt cache → fix the writer (atomic writes); never wipe the cache every build.

## Where the Time Goes

| Slow step | Fix | Reference |
|---|---|---|
| New worktree: `pod install`, disk, first build | Sparse worktree, Pods seeded from a sibling, JS-only = no native build | [worktrees.md](./references/worktrees.md) |
| Swift / ObjC / C in Xcode targets | Xcode CAS, prefix mapping across worktrees | [xcode.md](./references/xcode.md), [xcode-snippets.md](./references/xcode-snippets.md) |
| C/C++ in Pods, Android NDK/CMake | ccache (+ PCH settings) | [ccache.md](./references/ccache.md) |
| Kotlin / Java / dex / R8 | Gradle `--build-cache`, persistent Gradle home | [ccache.md](./references/ccache.md) |
| "Bundle React Native code and images", `createBundle*JsAndAssets` | Persistent Metro cache, atomic `FileStore` | [metro.md](./references/metro.md) |
| Tests, type check | Affected tests, task cache, root-cause slow tests, worker pools | [tests.md](./references/tests.md) |

## Traps

- `asc xcode archive` / `xcodebuild -quiet`: `-showBuildTimingSummary` prints nothing; use XCLogParser.
- RN/Expo Release: native targets finish early; once CAS/ccache are warm, the bundle phase is the critical path.
- ccache "Could not use precompiled header" → `CCACHE_PCH_EXTSUM=true` + PCH sloppiness.
- Cross-runner cache proofs: run in the real runner work paths; `/tmp` paths change base dirs and miss.
- Prefix mapping off for Release archives that upload dSYMs and on Xcode 27.0.
