## 🔴 Don't merge

This PR adds rate limiting to the API. The limiter lets every request through.

I left 1 comment on the diff.

- **Major** - No test covers a restart. `src/limiter.ts:62`
  <!-- review:F1.tests.2 round:1 -->
- **Minor** - No test covers the 429 reply. `src/limiter.ts:61`
  <!-- review:F1.tests.1 round:1 -->
- **Minor** - No test covers two clients at once. `src/limiter.ts:64`
  <!-- review:F1.tests.4 round:1 -->
- **Minor** - No test covers a zero limit. `src/limiter.ts:66`
  <!-- review:F1.tests.6 round:1 -->
- **Nit** - The test name repeats the module name. `src/limiter.ts:63`
  <!-- review:F1.tests.3 round:1 -->

<details><summary>2 more findings</summary>

- **Nit** - A test reads the clock. `src/limiter.ts:65`
  <!-- review:F1.tests.5 round:1 -->
- **Nit** - A fixture is unused. `src/limiter.ts:67`
  <!-- review:F1.tests.7 round:1 -->

</details>

Read 2 changed files for 6 aspects.

<details><summary>What I checked</summary>

- blockers: 2 files
- regressions: 2 files
- house-rules: 2 files
- data-model: 2 files
- scream: 2 files
- tests: 2 files

</details>

<details><summary>How this review ran</summary>

Round 1 · Fuel Max · 1 shard · 6 reviewers · run `8f3c2a1e`

</details>

<!-- review:summary round:1 -->


<!-- inline comment on src/limiter.ts:35-37 -->

**Blocker** - blockers - lines 35-37

**The check compares the count with the wrong limit.**

It reads the limit of the free plan for every client, so paid clients are cut off early.

**Fix:** Read the limit from the client's plan.

<!-- review:F1.blockers.1 round:1 -->
