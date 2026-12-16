#!/usr/bin/env bash
# Wrapper around /usr/bin/xcodebuild for local multi-worktree builds:
# keeps Xcode's default per-worktree DerivedData while sharing LLVM CAS
# compilation outputs, Xcode 27 prefix maps, and Package.resolved SPM checkouts.
set -euo pipefail

REAL_XCODEBUILD="/usr/bin/xcodebuild"
if [ "${XCODEBUILD_CACHED_ACTIVE:-0}" = "1" ]; then
  exec "$REAL_XCODEBUILD" "$@"
fi
export XCODEBUILD_CACHED_ACTIVE=1

ARGS=("$@")
EXTRA_ARGS=()

has_flag() {
  local needle="$1" arg
  for arg in "${ARGS[@]}"; do
    [ "$arg" = "$needle" ] && return 0
  done
  return 1
}

has_setting() {
  local key="$1" arg
  for arg in "${ARGS[@]}"; do
    case "$arg" in
      "$key"=*) return 0 ;;
    esac
  done
  return 1
}

ensure_setting() {
  local key="$1" val="$2"
  if ! has_setting "$key"; then
    EXTRA_ARGS+=("${key}=${val}")
  fi
}

cleanup_lock() {
  if [ -n "${ACTIVE_LOCK_DIR:-}" ] && [ -d "$ACTIVE_LOCK_DIR" ]; then
    python3 -c 'import shutil, sys; shutil.rmtree(sys.argv[1], ignore_errors=True)' "$ACTIVE_LOCK_DIR"
  fi
}

acquire_lock() {
  local lock_dir="$1" tries=0 pid=""
  while ! mkdir "$lock_dir" 2>/dev/null; do
    if [ -f "$lock_dir/pid" ]; then
      pid=$(cat "$lock_dir/pid" 2>/dev/null || true)
      if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
        python3 -c 'import shutil, sys; shutil.rmtree(sys.argv[1], ignore_errors=True)' "$lock_dir"
        continue
      fi
    fi
    tries=$((tries + 1))
    if [ "$tries" -ge 600 ]; then
      echo "error: timed out waiting for SPM package lock $lock_dir" >&2
      return 1
    fi
    sleep 1
  done
  ACTIVE_LOCK_DIR="$lock_dir"
  trap cleanup_lock EXIT INT TERM
  printf '%s\n' "$$" > "$lock_dir/pid"
}

release_lock() {
  cleanup_lock
  ACTIVE_LOCK_DIR=""
  trap - EXIT INT TERM
}

resolve_shared_packages() {
  local project_path="$1" shared_pkgs="$2" pkg_cache="$3" scheme_arg="${4:-}"
  local sentinel="$shared_pkgs/.resolved-ok"
  [ -f "$sentinel" ] && return 0

  mkdir -p "$(dirname "$shared_pkgs")" "$pkg_cache"
  acquire_lock "${shared_pkgs}.lock"
  if [ -f "$sentinel" ]; then
    release_lock
    return 0
  fi

  local resolve_cmd=(
    "$REAL_XCODEBUILD" -resolvePackageDependencies
    -project "$project_path"
    -clonedSourcePackagesDirPath "$shared_pkgs"
    -packageCachePath "$pkg_cache"
    -disableAutomaticPackageResolution
  )
  if [ -n "$scheme_arg" ]; then
    resolve_cmd+=(-scheme "$scheme_arg")
  fi

  mkdir -p "$shared_pkgs"
  local log_file
  log_file="$(mktemp)"
  if ! "${resolve_cmd[@]}" >"$log_file" 2>&1; then
    python3 -c 'import shutil, sys; shutil.rmtree(sys.argv[1], ignore_errors=True)' "$shared_pkgs"
    mkdir -p "$shared_pkgs"
    if ! "${resolve_cmd[@]}" >"$log_file" 2>&1; then
      cat "$log_file" >&2
      python3 -c 'import os, sys; os.path.exists(sys.argv[1]) and os.unlink(sys.argv[1])' "$log_file"
      release_lock
      return 1
    fi
  fi
  python3 -c 'import os, sys; os.path.exists(sys.argv[1]) and os.unlink(sys.argv[1])' "$log_file"
  touch "$sentinel"
  release_lock
}

for arg in "${ARGS[@]}"; do
  case "$arg" in
    -version|-help|-usage|-showsdks|-list|-showBuildSettings|-exportArchive|-exportNotarizedApp|-resolvePackageDependencies|-license)
      exec "$REAL_XCODEBUILD" "$@"
      ;;
  esac
done

PROJECT_ARG=""
WORKSPACE_ARG=""
SCHEME_ARG=""
COVERAGE_ON=0
i=0
while [ "$i" -lt "${#ARGS[@]}" ]; do
  arg="${ARGS[$i]}"
  case "$arg" in
    -project)
      if [ $((i + 1)) -lt "${#ARGS[@]}" ]; then
        PROJECT_ARG="${ARGS[$((i + 1))]}"
      fi
      ;;
    -workspace)
      if [ $((i + 1)) -lt "${#ARGS[@]}" ]; then
        WORKSPACE_ARG="${ARGS[$((i + 1))]}"
      fi
      ;;
    -scheme)
      if [ $((i + 1)) -lt "${#ARGS[@]}" ]; then
        SCHEME_ARG="${ARGS[$((i + 1))]}"
      fi
      ;;
    -enableCodeCoverage)
      if [ $((i + 1)) -lt "${#ARGS[@]}" ] && [ "${ARGS[$((i + 1))]}" = "YES" ]; then
        COVERAGE_ON=1
      fi
      ;;
    -enableCodeCoverage=YES|CLANG_COVERAGE_MAPPING=YES)
      COVERAGE_ON=1
      ;;
  esac
  i=$((i + 1))
done

SEARCH_DIR="$PWD"
if [ -n "$WORKSPACE_ARG" ]; then
  SEARCH_DIR="$(cd "$(dirname "$WORKSPACE_ARG")" 2>/dev/null && pwd || echo "$PWD")"
elif [ -n "$PROJECT_ARG" ]; then
  SEARCH_DIR="$(cd "$(dirname "$PROJECT_ARG")" 2>/dev/null && pwd || echo "$PWD")"
fi
WORKTREE_ROOT="$(git -C "$SEARCH_DIR" rev-parse --show-toplevel 2>/dev/null || echo "$SEARCH_DIR")"

HAS_COCOAPODS=0
if [ -n "$WORKSPACE_ARG" ] || [ -f "$SEARCH_DIR/Podfile" ]; then
  HAS_COCOAPODS=1
fi

XCODE_MAJOR=$("$REAL_XCODEBUILD" -version 2>/dev/null | awk '/^Xcode / {split($2, v, "."); print v[1]}' || true)
if [[ "$XCODE_MAJOR" =~ ^[0-9]+$ ]] && [ "$XCODE_MAJOR" -ge 26 ]; then
  CAS_PATH="${XCODE_CAS_PATH:-$HOME/Library/Developer/Xcode/DerivedData/CompilationCache.noindex}"
  CAS_LIMIT="${XCODE_CAS_LIMIT_SIZE:-20G}"
  ensure_setting COMPILATION_CACHE_ENABLE_CACHING YES
  ensure_setting COMPILATION_CACHE_CAS_PATH "$CAS_PATH"
  ensure_setting COMPILATION_CACHE_LIMIT_SIZE "$CAS_LIMIT"
  ensure_setting COMPILER_INDEX_STORE_ENABLE NO
  ensure_setting INDEX_ENABLE_DATA_STORE NO
  if [ "${XCODE_CACHE_DIAGNOSTICS:-0}" = "1" ]; then
    ensure_setting COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS YES
  fi

  if [ "$XCODE_MAJOR" -ge 27 ] && [ "$COVERAGE_ON" -eq 0 ] && [ "${XCODE_DISABLE_PREFIX_MAPPING:-0}" != "1" ]; then
    ensure_setting SWIFT_ENABLE_PREFIX_MAPPING YES
    ensure_setting SWIFT_ENABLE_PROJECT_PREFIX_MAPPING YES
    ensure_setting CLANG_ENABLE_PREFIX_MAPPING YES
    ensure_setting CLANG_ENABLE_PROJECT_PREFIX_MAPPING YES

    # Literal $(OBJROOT)/$(SYMROOT) lets xcodebuild expand each target's build dirs.
    # shellcheck disable=SC2016
    PREFIX_MAPPINGS='$(OBJROOT)=/^obj'
    if [ "$HAS_COCOAPODS" -eq 1 ]; then
      # shellcheck disable=SC2016
      PREFIX_MAPPINGS="${PREFIX_MAPPINGS} \$(SYMROOT)=/^sym"
    fi
    case "$WORKTREE_ROOT" in
      ""|*" "*|/tmp|/tmp/*|/private/tmp|/private/tmp/*) ;;
      *) PREFIX_MAPPINGS="${WORKTREE_ROOT}=/^wt ${PREFIX_MAPPINGS}" ;;
    esac
    ensure_setting SWIFT_OTHER_PREFIX_MAPPINGS "$PREFIX_MAPPINGS"
    ensure_setting CLANG_OTHER_PREFIX_MAPPINGS "$PREFIX_MAPPINGS"
  fi
fi

PROJECT_PATH=""
if [ -n "$PROJECT_ARG" ] && [ -d "$PROJECT_ARG" ]; then
  PROJECT_PATH="$PROJECT_ARG"
elif [ -z "$WORKSPACE_ARG" ]; then
  for candidate in "$SEARCH_DIR"/*.xcodeproj; do
    if [ -d "$candidate" ]; then
      PROJECT_PATH="$candidate"
      break
    fi
  done
fi

if [ -n "$PROJECT_PATH" ] && [ -z "$WORKSPACE_ARG" ] && ! has_flag -clonedSourcePackagesDirPath && [ "${XCODE_DISABLE_SHARED_PACKAGES:-0}" != "1" ]; then
  RESOLVED_PATH="$PROJECT_PATH/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
  if [ -f "$RESOLVED_PATH" ]; then
    PKG_HASH=$(shasum -a 256 "$RESOLVED_PATH" | cut -c1-12)
    PROJ_KEY=$(basename "$PROJECT_PATH" .xcodeproj | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9-')
    SHARED_ROOT="${XCODE_SHARED_PACKAGES_ROOT:-$HOME/Library/Developer/Xcode/DerivedData/SharedSourcePackages}"
    SHARED_PKGS="$SHARED_ROOT/${PROJ_KEY:-project}-${PKG_HASH}"
    PKG_CACHE="$SHARED_ROOT/package-cache"
    resolve_shared_packages "$PROJECT_PATH" "$SHARED_PKGS" "$PKG_CACHE" "$SCHEME_ARG"
    EXTRA_ARGS+=(-clonedSourcePackagesDirPath "$SHARED_PKGS")
    if ! has_flag -packageCachePath; then
      EXTRA_ARGS+=(-packageCachePath "$PKG_CACHE")
    fi
    if ! has_flag -disableAutomaticPackageResolution; then
      EXTRA_ARGS+=(-disableAutomaticPackageResolution)
    fi
    if ! has_flag -skipPackagePluginValidation; then
      EXTRA_ARGS+=(-skipPackagePluginValidation)
    fi
    if ! has_flag -skipMacroValidation; then
      EXTRA_ARGS+=(-skipMacroValidation)
    fi
  fi
fi

exec "$REAL_XCODEBUILD" "$@" ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}
