## 🟠 Changes needed

1 major finding should be fixed before merge, and 1 requirement is not met.

**2 findings** · 1 nit · read 9 of 10 files

- 🟠 Major · 🐛 Bug · Confirmed
  [The limit resets when the server restarts.](https://github.com/o/r/pull/1/files#diff-e5dc3bf6eb0828c0f06d81c0870634da77211acd0505554d93c3e268999e3fccR42) · New
  <!-- review-location: src/limiter.ts:42 -->
  <!-- review:F2.regressions.1 round:2 -->

- 🟡 Minor · 🧪 Tests
  [No test covers the 429 reply.](https://github.com/o/r/pull/1/files#diff-7859a5148ded19af212367ec9a3558864109c5515dea657bc8f11ee238765dc7) · Still open
  <!-- review-location: src/api.test.ts -->
  <!-- review:F1.tests.1 round:2 -->

<details><summary>What this PR does</summary>

This PR adds rate limiting to the API. One problem: the limit resets when the server restarts.

- R1 Met: Each client gets its own limit.

- R2 Not met: The limit resets on restart.

</details>

<details><summary>Why this verdict</summary>

- 🔴 Blocker: don't merge

- 🟠 Major: changes needed

- 🟡 Minor: mergeable

- ⚪ Nit: mergeable

- A requirement not met: changes needed

- Confirmed: an input traced, by reading the code, to a wrong result. Potential: the code allows an input that can reach a failure, under a stated assumption.

- No verdict while a reviewer failed or the review read under 90% of its files.

</details>

<details><summary>Files not read (2)</summary>

- `package-lock.json` (generated)

- `docs/guide.md` (deferred: prose only &lt;!-- no code)

</details>

<details><summary>Outside the diff · Discarded (2)</summary>

- **Duplicate**: The limit resets when the server restarts. `src/limiter.ts:42`

- **Outside the diff**: a reviewer's note the review could not read (about the old limiter)

  <details><summary>The note</summary>

  ```
  Unread under `## Findings`: the limiter is `fine`
  ```

  </details>

</details>

<details><summary>Nits (1)</summary>

- ⚪ Nit · 📐 Design
  [\`cnt\` reads better as \`count\`.](https://github.com/o/r/pull/1/files#diff-e5dc3bf6eb0828c0f06d81c0870634da77211acd0505554d93c3e268999e3fccR12) · New
  <!-- review-location: src/limiter.ts:12 -->
  <!-- review:F2.house-rules.1 round:2 -->

</details>

<details><summary>Since last review</summary>

- New: 2

- Still open: 1

- Fixed: 1

- Refuted: 1

</details>

<details><summary>How this review ran</summary>

Round 2 · Fuel Max · 12m 34s

4 reviewers: 2 on claude-opus-4-5 · 1 on claude-sonnet-4-5 · 1 on the default model

Reviewer tokens: 182400 in (150000 cached) · 9310 out

</details>

<!-- review:summary round:2 -->


<!-- inline comment on src/limiter.ts:42 -->

🟠 Major · 🐛 Bug · Confirmed

**The limit resets when the server restarts.**

The counter lives in memory.

**Fix:** Keep the counter in Redis.

<details><summary>Why this was flagged</summary>

After a deploy, every client gets a fresh quota.

</details>

<!-- review-location: src/limiter.ts:42 -->
<!-- review:F2.regressions.1 round:2 -->
