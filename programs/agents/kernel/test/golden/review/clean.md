## ✅ Mergeable

This PR adds rate limiting to the API.

I found nothing to change.

Read 2 changed files for 6 aspects.

<details><summary>What I checked</summary>

- blockers: 2 files
- regressions: 2 files
- house-rules: 2 files
- data-model: 2 files
- scream: 2 files
- tests: 2 files

</details>

<details><summary>Since last review: 2 fixed</summary>

- Fixed: 2

</details>

<details><summary>Dropped: 1 finding</summary>

- Not reproduced: 1

</details>

<details><summary>Requirements: 2 met</summary>

- R1 Met: Each client gets its own limit.
- R2 Met: A client over the limit gets a 429 reply.

</details>

<details><summary>How this review ran</summary>

Round 3 · Fuel Max · 1 shard · 6 reviewers · run `8f3c2a1e`

</details>
