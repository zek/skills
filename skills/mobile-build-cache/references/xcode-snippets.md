# Xcode CAS Configuration & Diagnostics Reference

## 1. XcodeGen (`project.yml`) for Xcode GUI CAS

```yaml
settings:
  base:
    COMPILATION_CACHE_ENABLE_CACHING: YES
    COMPILATION_CACHE_CAS_PATH: $(HOME)/Library/Developer/Xcode/DerivedData/CompilationCache.noindex
    COMPILATION_CACHE_LIMIT_SIZE: 20G
```

Keep prefix mappings out of `project.yml` so Xcode GUI breakpoints stay bound to real paths.

## 2. CocoaPods `Podfile` (`post_install`)

```ruby
projects.each do |project|
  project.build_configurations.each do |build_configuration|
    build_configuration.build_settings['COMPILATION_CACHE_ENABLE_CACHING'] = 'YES'
    build_configuration.build_settings['COMPILATION_CACHE_CAS_PATH'] = '$(HOME)/Library/Developer/Xcode/DerivedData/CompilationCache.noindex'
    build_configuration.build_settings['COMPILATION_CACHE_LIMIT_SIZE'] = '20G'
  end
  # ... existing target loop
end
```

Check `Pods/Pods.xcodeproj/project.pbxproj` afterwards for `COMPILATION_CACHE_ENABLE_CACHING = YES`. If the host uses a newer `bun`/`node` store layout than CI, revert unintended lockfile and `REACT_NATIVE_PATH` churn before committing.

## 3. React Native / Expo `xcode-shim`

`scripts/xcode-shim/xcodebuild` (`chmod +x`):

```bash
#!/usr/bin/env bash
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/xcodebuild-cached.sh" "$@"
```

In `package.json`:

```json
"ios": "PATH=\"$PWD/scripts/xcode-shim:$PATH\" expo run:ios"
```

## 4. Test `#filePath` Fix (`project.yml` / `.xcscheme`)

Add `SRCROOT` as a scheme test env var:

```yaml
schemes:
  App:
    test:
      environmentVariables:
        - variable: PROJECT_IOS_DIR
          value: $(SRCROOT)
          isEnabled: true
```

In Swift tests:

```swift
private static func iosDirectory(file: StaticString = #filePath) -> URL {
    if let root = ProcessInfo.processInfo.environment["PROJECT_IOS_DIR"], !root.isEmpty {
        return URL(fileURLWithPath: root, isDirectory: true)
    }
    return URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent()
}
```

## 5. GitHub Actions macOS Runner Snippet

```bash
XCODE_MAJOR="$(xcodebuild -version | awk '/^Xcode / {split($2, v, "."); print v[1]}')"
CAS_ARGS=()
if [[ "$XCODE_MAJOR" =~ ^[0-9]+$ ]] && [ "$XCODE_MAJOR" -ge 26 ]; then
  CAS_PATH="${RUNNER_TOOL_CACHE:-$HOME/Library/Developer/Xcode/DerivedData}/xcode-compilation-cache"
  CAS_ARGS+=(
    COMPILATION_CACHE_ENABLE_CACHING=YES
    "COMPILATION_CACHE_CAS_PATH=$CAS_PATH"
    COMPILATION_CACHE_LIMIT_SIZE=25G
    COMPILER_INDEX_STORE_ENABLE=NO
    INDEX_ENABLE_DATA_STORE=NO
  )
fi
```

Keep prefix mapping OFF for CI archives (dSYM uploads) and Xcode 27.0 (`swiftlang/swift#92545`).

## 6. Parsing Diagnostics & Investigating Misses

Xcode 27 emits CAS diagnostics across both Swift and Clang formats:

```bash
tr '[:upper:]' '[:lower:]' < build.log \
  | grep -oE '(local cache (found|miss)|replay cache (hit|miss)|(remark|note): cache (hit|miss))' \
  | sort | uniq -c
```

To inspect what missed and verify prefix maps on a target:
1. Check `SwiftDriver\ Compilation <Target>` in `build.log` for `-explicit-module-build`, `-cache-compile-job`, and `-scanner-prefix-map` flags.
2. Dump `-fdepscan` / CAS key misses on the target build log; any remaining absolute `/Users/...` or per-worktree DerivedData path inside `GeneratedModuleMaps*` or sibling target frameworks needs `$(OBJROOT)=/^obj` or `$(SYMROOT)=/^sym` (or a shared `-clonedSourcePackagesDirPath`).
3. Measure CAS size with `du -sh "$HOME/Library/Developer/Xcode/DerivedData/CompilationCache.noindex"`.

## 7. Archive Step Times (XCLogParser)

Works after `asc xcode archive` or `xcodebuild -quiet`. Point `DERIVED` at the archive's `-derivedDataPath` (or default `DerivedData/<Project>-*`).

```bash
LOG=$(ls -t "$DERIVED"/Logs/Build/*.xcactivitylog | head -n 1)
command -v xclogparser >/dev/null || brew install xclogparser
xclogparser parse --file "$LOG" --reporter flatJson --output steps.json
jq -r '
  (map(select(.type == "main")) | first | .startTimestamp) as $t0
  | "Longest steps (duration, start offset):",
    (map(select(.type == "detail")) | sort_by(-.duration) | .[:25][]
     | "\(.duration | floor)s @\(.startTimestamp - $t0 | floor)s \(.detailStepType) \(.title[0:110])"),
    "Total by step type:",
    (map(select(.type == "detail")) | group_by(.detailStepType)
     | map({type: .[0].detailStepType, n: length, s: (map(.duration) | add)}) | sort_by(-.s)[]
     | "\(.s | floor)s \(.type) (\(.n))"),
    "Longest targets:",
    (map(select(.type == "target")) | sort_by(-.duration) | .[:10][]
     | "\(.duration | floor)s @\(.startTimestamp - $t0 | floor)s \(.title)")
' steps.json
```

Read it:
- `@offset` + duration = critical path; summed totals overlap (parallel steps).
- `scriptExecution` on top (RN bundle, expo-updates, Sentry upload): CAS cannot help → [metro.md](./metro.md).
- `cCompilation` / `swiftCompilation` on top: CAS or ccache misses → §6, [ccache.md](./ccache.md).
- Keep the step non-fatal in CI (`|| true`).
