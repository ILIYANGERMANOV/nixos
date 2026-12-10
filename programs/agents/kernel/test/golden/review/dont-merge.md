## 🔴 Don't merge

1 blocker must be fixed before merge.

**6 findings** · 2 nits · read 2 of 2 files

- 🔴 Blocker · 🐛 Bug · Confirmed
  [The check compares the count with the wrong limit.](https://github.com/o/r/pull/1/files#diff-e5dc3bf6eb0828c0f06d81c0870634da77211acd0505554d93c3e268999e3fccR35-R37) · New
  <!-- review-location: src/limiter.ts:35-37 -->
  <!-- review:F1.blockers.1 round:1 -->

- 🟠 Major · 🧪 Tests
  [No test covers a restart.](https://github.com/o/r/pull/1/files#diff-e5dc3bf6eb0828c0f06d81c0870634da77211acd0505554d93c3e268999e3fccR62) · New
  <!-- review-location: src/limiter.ts:62 -->
  <!-- review:F1.tests.2 round:1 -->

- 🟡 Minor · 🧪 Tests
  [No test covers the 429 reply.](https://github.com/o/r/pull/1/files#diff-e5dc3bf6eb0828c0f06d81c0870634da77211acd0505554d93c3e268999e3fccR61) · New
  <!-- review-location: src/limiter.ts:61 -->
  <!-- review:F1.tests.1 round:1 -->

- 🟡 Minor · 🧪 Tests
  [No test covers two clients at once.](https://github.com/o/r/pull/1/files#diff-e5dc3bf6eb0828c0f06d81c0870634da77211acd0505554d93c3e268999e3fccR64) · New
  <!-- review-location: src/limiter.ts:64 -->
  <!-- review:F1.tests.4 round:1 -->

- 🟡 Minor · 🧪 Tests
  [No test covers a zero limit.](https://github.com/o/r/pull/1/files#diff-e5dc3bf6eb0828c0f06d81c0870634da77211acd0505554d93c3e268999e3fccR65) · New
  <!-- review-location: src/limiter.ts:65 -->
  <!-- review:F1.tests.5 round:1 -->

<details><summary>1 more finding</summary>

- 🟡 Minor · 🧪 Tests
  [No test covers a burst.](https://github.com/o/r/pull/1/files#diff-e5dc3bf6eb0828c0f06d81c0870634da77211acd0505554d93c3e268999e3fccR66) · New
  <!-- review-location: src/limiter.ts:66 -->
  <!-- review:F1.tests.6 round:1 -->

</details>

<details><summary>What this PR does</summary>

This PR adds rate limiting to the API. The limiter lets every request through.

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

<details><summary>Nits (2)</summary>

- ⚪ Nit · 🧪 Tests
  [The test name repeats the module name.](https://github.com/o/r/pull/1/files#diff-e5dc3bf6eb0828c0f06d81c0870634da77211acd0505554d93c3e268999e3fccR63) · New
  <!-- review-location: src/limiter.ts:63 -->
  <!-- review:F1.tests.3 round:1 -->

- ⚪ Nit · 🧪 Tests
  [A fixture is unused.](https://github.com/o/r/pull/1/files#diff-e5dc3bf6eb0828c0f06d81c0870634da77211acd0505554d93c3e268999e3fccR67) · New
  <!-- review-location: src/limiter.ts:67 -->
  <!-- review:F1.tests.7 round:1 -->

</details>

<details><summary>How this review ran</summary>

Round 1 · Fuel Max · 12m 34s

4 reviewers: 2 on claude-opus-4-5 · 1 on claude-sonnet-4-5 · 1 on the default model

Reviewer tokens: 182400 in (150000 cached) · 9310 out

</details>

<!-- review:summary round:1 -->


<!-- inline comment on src/limiter.ts:35-37 -->

🔴 Blocker · 🐛 Bug · Confirmed

**The check compares the count with the wrong limit.**

It reads the limit of the free plan for every client, so paid clients are cut off early.

**Fix:** Read the limit from the client's plan.

<!-- review-location: src/limiter.ts:35-37 -->
<!-- review:F1.blockers.1 round:1 -->
