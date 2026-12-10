## ✅ Mergeable

Nothing to change was found.

**0 findings** · read 2 of 2 files

<details><summary>What this PR does</summary>

This PR adds rate limiting to the API.

- R1 Met: Each client gets its own limit.

- R2 Met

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

<details><summary>Outside the diff · Discarded (1)</summary>

- **Disputed**: The key may hold a user name. `src/limiter.ts:18`: the limit is per process by design

</details>

<details><summary>Since last review</summary>

- Fixed: 2

</details>

<details><summary>How this review ran</summary>

Round 3 · Fuel Max · 6 reviewers

</details>

<!-- review:summary round:3 -->
