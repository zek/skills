# Parallel Worktrees on One Mac (native apps)

Disk per worktree, measured: checkout ~1 GB; native build +~10 GB `DerivedData`; simulator 1-5 GB; fresh CocoaPods `Pods/` ~1.8 GB.

## Rules

1. Change in a few folders (docs, copy, one package) → sparse worktree: root files + those folders only (`git sparse-checkout set --cone <dirs>`), a few MB.
2. JS/TS-only change → no `pod install`, no native build: install an already built dev client into this worktree's simulator and point it at this worktree's Metro.
3. Native change → build with the shared CAS + prefix maps ([xcode.md](./xcode.md)), default per-worktree `DerivedData`.
4. One simulator per worktree, named after the worktree, reused; never ad-hoc ones.
5. Done (merged or abandoned) → delete the simulator, the worktree's `DerivedData` and temp dirs, then `git worktree remove`.

## Seed Pods From a Sibling Worktree

APFS clone (`cp -Rc`) of a sibling's `Pods/` costs no disk until files diverge; `pod install` then rewrites the worktree-specific files (absolute paths in xcconfigs, `React-VFS.yaml`). Measured: 648 MB and 21 s instead of 1,765 MB and 35 s.

1. Only when `Pods/` is missing.
2. Seed = the sibling whose `Pods/Manifest.lock` differs least from this `Podfile.lock` (a different RN version leaves Local Podspecs `pod install` refuses).
3. Same APFS volume only: compare `df` devices, not `stat -f %d`; `cp -c` across volumes silently does a full copy.
4. Clone into `Pods.seeding`, rename to `Pods` only when complete: CocoaPods trusts a matching manifest entry and never restores a half-copied pod.
5. Always run `pod install` right after the clone: a cloned `Pods/` still points at the sibling's paths and would compile the sibling's sources.
