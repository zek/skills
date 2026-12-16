---
name: xcode-compilation-cache
description: >-
  Configure, verify, and troubleshoot Xcode 26+ LLVM compilation caching (CAS) and Xcode 27+ cross-worktree prefix mapping for fast parallel git worktree builds, Xcode GUI builds, SPM, CocoaPods, React Native/Expo, and macOS CI runners. Use when speeding up iOS/macOS Xcode builds, setting up multi-agent worktree caching, fixing low CAS hit rates, or adding CAS to CI workflows.
---

# Xcode Compilation Cache

Each worktree keeps an isolated default `DerivedData` while sharing one content-addressed compilation cache (`CompilationCache.noindex`) and rewriting worktree-specific paths with Xcode 27 prefix maps.

## Compatibility Matrix

| Surface | CAS (`COMPILATION_CACHE_*`) | Index Store Off | Prefix Mapping | Shared Deps |
|---|---|---|---|---|
| Local CLI / multi-worktree | Xcode >= 26 | Yes | Xcode >= 27 (off for coverage) | SPM `Package.resolved` key or CocoaPods |
| Xcode GUI (`Cmd+B`) | Xcode >= 26 | No | Off (preserves LLDB breakpoints) | Default per-worktree |
| macOS CI (constant paths) | Xcode >= 26 | Yes | Off (avoids Xcode 27.0 crash & dSYM path shifts) | Runner cache |
| macOS CI (parallel multi-dir) | Xcode >= 26 | Yes | Xcode >= 27.2+ (debug builds/tests only) | `Package.resolved` key |

## Setup Workflow

1. **Audit project:**
   - Check Xcode major version (`xcodebuild -version`).
   - Identify project layout: XcodeGen (`project.yml`), CocoaPods (`.xcworkspace` + `Podfile`), React Native/Expo (`package.json` `ios` script), SPM (`Package.resolved`), and `ccache` (`USE_CCACHE`).
   - Check disabled explicit modules: `grep -rn 'SWIFT_ENABLE_EXPLICIT_MODULES = NO'`.
   - Check test path literals: `grep -rn '#filePath\|#file' *Tests/`.
   - Check macOS CI workflows for `xcodebuild` or `asc xcode archive`.

2. **Install CLI wrapper:**
   - Copy [scripts/xcodebuild-cached.sh](./scripts/xcodebuild-cached.sh) into the repo (for example `ios/scripts/xcodebuild-cached.sh`, `chmod +x`).
   - Wrapper keeps `/usr/bin/xcodebuild`, guards against recursion (`XCODEBUILD_CACHED_ACTIVE=1`), enables CAS + `20G` limit on Xcode >= 26, enables prefix mapping (`$WORKTREE_ROOT=/^wt $(OBJROOT)=/^obj`, plus `$(SYMROOT)=/^sym` for CocoaPods workspaces) on Xcode >= 27, and shares `Package.resolved`-keyed SPM checkouts for non-workspace projects.

3. **Wire React Native / Expo CLI (if applicable):**
   - Add an executable 2-line shim `scripts/xcode-shim/xcodebuild` that `exec`s `xcodebuild-cached.sh`.
   - Prepend `PATH="$PWD/scripts/xcode-shim:$PATH"` before `expo run:ios` in `package.json`.
   - Update any script-guard tests whose regex expects `&& expo ` directly.

4. **Enable Xcode GUI (`Cmd+B`) CAS (optional, recommended):**
   - Set project-level `Debug` and `Release` build settings (in `project.yml` -> `settings.base` or `.pbxproj` project configs):
     - `COMPILATION_CACHE_ENABLE_CACHING = YES`
     - `COMPILATION_CACHE_CAS_PATH = $(HOME)/Library/Developer/Xcode/DerivedData/CompilationCache.noindex`
     - `COMPILATION_CACHE_LIMIT_SIZE = 20G`
   - Do NOT enable prefix mapping in `project.yml` or `.pbxproj`; keep it CLI-only so GUI debugging/breakpoints work normally.
   - For CocoaPods, apply those same three settings to `project.build_configurations` inside `post_install` in `Podfile`.
   - Run `xcodegen generate` or `pod install`, then strip any unrelated worktree-name `PBXGroup` or lockfile churn before committing (keep `Pods/` locally during build verification).

5. **Unlock explicit Swift modules (`SWIFT_ENABLE_EXPLICIT_MODULES`):**
   - Legacy templates sometimes pin `SWIFT_ENABLE_EXPLICIT_MODULES = NO`, which excludes app, widget, watch, and extension Swift files from CAS.
   - Flip `SWIFT_ENABLE_EXPLICIT_MODULES = YES` (Debug + Release) and verify both Debug Simulator and Release Device builds succeed (`-explicit-module-build` and `-cache-compile-job` in compiler flags).

6. **Fix `#filePath` / `#file` test path assumptions:**
   - Prefix mapping rewrites `#filePath` to `/^src/...` or `/^wt/...`.
   - Add an env var such as `PROJECT_IOS_DIR=$(SRCROOT)` to the test scheme's `TestAction` `environmentVariables`, and resolve paths from `ProcessInfo.processInfo.environment` before falling back to `#filePath`.

7. **Configure macOS CI runners:**
   - Enable `COMPILATION_CACHE_ENABLE_CACHING=YES`, persistent `COMPILATION_CACHE_CAS_PATH` (under `$RUNNER_TOOL_CACHE` when set), `COMPILATION_CACHE_LIMIT_SIZE=25G`, `COMPILER_INDEX_STORE_ENABLE=NO`, `INDEX_ENABLE_DATA_STORE=NO` on Xcode >= 26.
   - Leave prefix mapping OFF on Xcode 27.0 runners (see Critical Traps) and on Release archive jobs that upload dSYMs (for example Sentry).
   - Keep `USE_CCACHE=1` when already used for C/C++/ObjC Pods: `swift-build` ignores non-`clang` wrapper basenames so Swift still uses CAS while `ccache` serves Pods C/C++.

8. **Verify and benchmark:**
   - Inspect resolved settings: `xcodebuild -showBuildSettings ... | grep -E 'COMPILATION_CACHE|EXPLICIT_MODULES'`.
   - Run cold build with `XCODE_CACHE_DIAGNOSTICS=1` (adds `COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES`).
   - Run clean-`DerivedData` or second-worktree warm build with `XCODE_CACHE_DIAGNOSTICS=1`, count hits vs misses, and remove temporary benchmark worktrees and `DerivedData` dirs using literal absolute paths.

## Critical Traps

- **Unmapped `$(OBJROOT)`, `$(SYMROOT)`, and `SourcePackages`:** `SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES` only maps `PROJECT_DIR`, `PROJECT_TEMP_DIR`, and `BUILT_PRODUCTS_DIR`. Always map `$(OBJROOT)=/^obj`, add `$(SYMROOT)=/^sym` for CocoaPods sibling targets, and share SPM checkouts outside per-worktree `DerivedData`.
- **Xcode 27.0 prefix mapping bug (`swiftlang/swift#92545`):** Xcode 27.0 can crash `SWBBuildService` (`SIGABRT`) when mixing cached diagnostics or prefix maps. Check `xcodebuild -version` on CI runners before enabling prefix mapping remotely.
- **Code coverage incompatibility:** Disable prefix mapping when `-enableCodeCoverage YES` or `CLANG_COVERAGE_MAPPING=YES` is passed (`llvm-cov` needs real source paths).
- **Explicit modules opt-out:** `SWIFT_ENABLE_EXPLICIT_MODULES = NO` silently skips Swift CAS for those targets without error.
- **XcodeGen & lockfile side effects:** Running `xcodegen generate` inside a worktree with gitignored `.xcconfig` files or nested relative paths can rewrite `mainGroup` names in `project.pbxproj`. Running `pod install` under newer `bun`/node stores can rewrite lockfile paths and `REACT_NATIVE_PATH` hashes. Diff carefully and revert unrelated noise.
- **`-showBuildSettings` limit display quirk:** `xcodebuild -showBuildSettings` prints `COMPILATION_CACHE_LIMIT_SIZE = 0` in the target section even when overridden on CLI or in `project.pbxproj`; `SWBCore.CASOptions` still enforces it during builds.
- **Bounded disk size:** Always set `COMPILATION_CACHE_LIMIT_SIZE` (`20G` local, `25G` CI) so `CompilationCache.noindex` does not grow unbounded.
- **Headless SPM plugins/macros:** Pass `-skipPackagePluginValidation -skipMacroValidation` for non-interactive SPM builds.

See [references/troubleshooting.md](./references/troubleshooting.md) for copy-paste snippets and diagnostic log parsing.
