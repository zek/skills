# Metro (React Native / Expo bundle phase)

In a Release archive, "Bundle React Native code and images" runs Metro inside Xcode; Android runs it in `createBundleReleaseJsAndAssets`. CAS and ccache do not touch it.

Measured (Expo + RN 0.88, Hermes, tree shaking on, self-hosted Mac): native targets done @95 s; bundle 497 s cold, 372 s first warm archive; `expo-updates` resources 73 s → 15 s.

## Rules

1. Keep Metro's cache (`$TMPDIR/metro-cache`, `os.tmpdir()`) between builds on persistent runners. Never `rm -rf` it in prebuild.
2. `metro-cache` < 0.88.2 writes `FileStore` entries in place: a cancelled build leaves a truncated entry that reads back as valid → broken bundle. Fix: backport 0.88.2 `FileStore` as a package patch (`bun patch` / `patch-package`), not a cache wipe.
3. Check the pinned version: `@expo/metro` pins `metro-cache` exactly; drop the patch once it pins >= 0.88.2.
4. Test the patch on the real seam: load `FileStore` through the app's resolver, make `fs.writeFile` write half then throw, assert `get` → `null` and no leftover files.

## 0.88.2 FileStore Write (backport core)

```js
const BINARY_MARKER = 0x01; // nonzero: zero-filled or pre-patch (0x00) entries read as a miss
const RENAME_CONFLICT_CODES = new Set(["EACCES", "EBUSY", "EPERM"]);

const suffix = crypto.randomBytes(8).toString("hex");
const tempPath = `${filePath}.${process.pid}.${suffix}.tmp`;
try {
  await fs.promises.writeFile(tempPath, content);
  await fs.promises.rename(tempPath, filePath);
} catch (err) {
  await fs.promises.rm(tempPath, { force: true }).catch(() => {});
  if (err.syscall === "rename" && RENAME_CONFLICT_CODES.has(err.code) && fs.existsSync(filePath)) return;
  throw err;
}
```

Patch both `src/stores/FileStore.js` and `.js.flow`; `get` checks `data[0] === BINARY_MARKER`.

## Profile Locally

1. Same flags as the archive: `expo export:embed --platform ios --dev false --minify false` (Hermes path passes `--minify false`), same env (`NODE_ENV=production`, tree-shaking flags).
2. Own cache dir per run (`TMPDIR=<scratch>`), run cold then warm 2-3x; A/B with swapped order before trusting a gain.
3. Cost sinks seen: Expo tree shaking (`EXPO_UNSTABLE_TREE_SHAKING`) serial reconcile/treeshake on the main thread; DOM components (`'use dom'`) add one web bundle each with terser.
