## ⚠️ Changes needed

This PR adds rate limiting to the API. One problem: the limit resets when the server restarts.

I left 1 comment on the diff.

- **Minor** - Raised again: No test covers the 429 reply. `src/api.test.ts`
  <!-- review:F1.tests.1 round:2 -->
- **Nit** - `cnt` reads better as `count`. `src/limiter.ts:12`
  <!-- review:F2.house-rules.1 round:2 -->

Read 2 changed files for 6 aspects. Skipped 2 files out of the plan.

<details><summary>What I checked</summary>

- blockers: 2 files
- regressions: 2 files
- house-rules: 2 files
- data-model: 2 files
- scream: 2 files
- tests: 2 files

</details>

<details><summary>Not checked: 2 skipped files</summary>

- `package-lock.json` (generated)
- `docs/guide.md` (deferred: prose only &lt;!-- no code)

</details>

<details><summary>Since last review: 1 raised again, 1 fixed, 1 withdrawn</summary>

- Raised again: 1
- Fixed: 1
- Withdrawn: 1

</details>

<details><summary>Dropped: 1 finding</summary>

- Duplicate: 1

</details>

<details><summary>Requirements: 1 met, 1 not met</summary>

- R1 Met: Each client gets its own limit.
- R2 Not met: The limit resets on restart.

</details>

<details><summary>How this review ran</summary>

Round 2 · Fuel Max · 3 shards · 14 reviewers · run `8f3c2a1e`

</details>

<!-- review:summary round:2 -->


<!-- inline comment on src/limiter.ts:42 -->

**Major** - regressions

**The limit resets when the server restarts.**

The counter lives in memory. After a deploy, every client gets a fresh quota.

**Fix:** Keep the counter in Redis.

<!-- review:F2.regressions.1 round:2 -->
