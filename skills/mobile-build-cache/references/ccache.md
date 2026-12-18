# ccache: Pods (Xcode) and Android NDK (CMake)

## Shared Rules

1. Persistent `CCACHE_DIR` outside `$RUNNER_TEMP` (wiped per job); one dir per host so parallel runners share hits.
2. `CCACHE_MAXSIZE` fits one full build: RN/Expo app ~1.2-2 GB per platform; set `10G`. Too small = evicted mid-build, hit rate looks random.
3. `ccache --zero-stats` before the build, `ccache --show-stats --verbose` after: per-build hits, misses, uncacheable reasons.
4. Paths differ per checkout/runner → `CCACHE_BASEDIR` (colon list of roots), `CCACHE_NOHASHDIR=true`, `CCACHE_COMPILERCHECK=content`.
5. First build after a config change fills the cache (misses); judge the second.

## Precompiled Headers

`--show-stats --verbose` shows "Could not use precompiled header" → set both:

```bash
export CCACHE_PCH_EXTSUM=true
export CCACHE_SLOPPINESS=pch_defines,time_macros,include_file_mtime,include_file_ctime
```

Reanimated, Worklets and Expo ship `pch-ccache.cmake` + `-Xclang -fno-pch-timestamp`; their `.sum` files are written only with `pch_external_checksum`. Measured (RN 0.88 Android, 4 ABIs): uncacheable 780 → 40 of ~1,820 calls.

## Xcode / CocoaPods

- RN `Podfile`: `USE_CCACHE=1` (RN's `ccache_enabled`) wraps clang for Pods C/C++/ObjC; Swift keeps CAS ([xcode.md](./xcode.md)).
- CI env: `CCACHE_BINARY`, `CCACHE_DIR="$HOME/Library/Caches/<app>-ccache"`, `CCACHE_MAXSIZE=10G`.
- Measured: 99.95% hits warm; C compile total ~80 s. Not the critical path once warm.

## Android NDK (CMake, Gradle)

```bash
if command -v ccache >/dev/null; then
  export CMAKE_C_COMPILER_LAUNCHER=ccache CMAKE_CXX_COMPILER_LAUNCHER=ccache   # CMake >= 3.17 reads these per library
  export CCACHE_BASEDIR="${CCACHE_BASEDIR:-$REPO_DIR:$ANDROID_HOME}"
  export CCACHE_COMPILERCHECK=content CCACHE_NOHASHDIR=true
  export CCACHE_PCH_EXTSUM=true
  export CCACHE_SLOPPINESS=pch_defines,time_macros,include_file_mtime,include_file_ctime
  ccache --zero-stats >/dev/null
fi
(cd android && ./gradlew --build-cache app:bundleRelease)
command -v ccache >/dev/null && ccache --show-stats --verbose
```

- RN's `ReactNative-application.cmake` also sets `RULE_LAUNCH_COMPILE ccache`; the resulting `ccache ccache clang++` works.
- `--build-cache`: Gradle reuses Kotlin, Java, dex, R8 outputs. Gradle user home must persist (self-hosted: Java's `user.home` comes from passwd, not `$HOME`).
- Linux CI install: pinned `ccache-<ver>-linux-x86_64-musl-static.tar.xz` from GitHub releases + `sha256sum -c` (verify the minisign signature once when pinning).

```yaml
- name: Install ccache
  run: |
    archive="ccache-$CCACHE_VERSION-linux-x86_64-musl-static"
    tools="$RUNNER_TEMP/ccache"
    mkdir -p "$tools"
    curl -fsSL -o "$tools/$archive.tar.xz" "https://github.com/ccache/ccache/releases/download/v$CCACHE_VERSION/$archive.tar.xz"
    echo "$CCACHE_LINUX_X86_64_SHA256  $tools/$archive.tar.xz" | sha256sum -c -
    tar -xJf "$tools/$archive.tar.xz" -C "$tools" --strip-components=1 "$archive/ccache"
    echo "$tools" >> "$GITHUB_PATH"
    echo "CCACHE_DIR=$HOME/.cache/<app>/android-ccache" >> "$GITHUB_ENV"
    echo "CCACHE_MAXSIZE=10G" >> "$GITHUB_ENV"
```

- Measured (RN 0.88 + Expo, 4 ABIs, Ryzen 5 3600): Gradle 14m46s → 7m28s (`--build-cache` + ccache), then 6m47s.
- Prove cross-runner hits inside the real runner work paths, not `/tmp` (different base dirs miss).
