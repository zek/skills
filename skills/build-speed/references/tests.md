# CI Tests and Type Checks

## Rules

1. Measure per test file before changing anything: the reporter's per-file durations, sorted.
2. Run only affected tests on PRs: changed files → importers via the import graph → their test files. Full suite when `package.json`, the lockfile, a patch or the test config changes, and on `main`.
3. Type check through a task cache (Turborepo/Nx): unchanged packages replay from cache. Cache key must include the lockfile and tsconfig chain.
4. Slow test = a finding: fix the shared cause (setup that repeats expensive work per test, real timers, real network), never raise timeouts or add retries.
5. Split runtimes into their own worker pools: DOM/web tests (jsdom, happy-dom) next to plain unit tests slow every worker.
6. Judge on the same runner class: core count changes suite time several-fold; pin heavy suites to big runners.

## Measured (RN/Expo monorepo, ~30k tests)

- One shared per-test setup fix: full suite 197 s → 157 s.
- Web tests moved to their own worker pool: 157 s → 119 s.
- Type check: fully cached when no package changed.
