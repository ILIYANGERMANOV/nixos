## ❓ Review incomplete

This review gives no verdict: it lacks the data one needs.
- No plan: the review went past its plan step.
- blockers failed: its retries or successors ran out, and its files stay unread.
- G1 never handed back.
- Read 2 of 5 files to review: a verdict needs 90%.

The limiter resets on restart; the review read too little.

I left 1 comment on the diff.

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


<!-- inline comment on src/limiter.ts:42 -->

**Major** - regressions

**The limit resets when the server restarts.**

The counter lives in memory. After a deploy, every client gets a fresh quota.

**Fix:** Keep the counter in Redis.

<!-- review:F1.regressions.1 round:1 -->
