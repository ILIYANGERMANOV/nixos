# claude-kategory

`claude-kategory` is kategory's Claude Code build: a harness-wrapper that
runs each task as a state machine. Give `/engineer` a task and it hands back
a pull request. Why it is built this way: [docs/harness/README.md](harness/README.md).

Everything lives in `~/.claude-kategory`, so your own `~/.claude` and
`~/.claude.json` stay untouched.

> [!WARNING]
> Experimental and use at your own risk: agents read files, run commands and
> can send what they read to Anthropic, GitHub and MCP servers. Read the
> [Disclaimer](#disclaimer) first.

Runs on macOS (Apple silicon) and Linux (x86_64, aarch64).

Rather OpenCode on DeepSeek? See [opencode-kategory](#opencode-opencode-kategory).

## Prerequisites

- **Nix.** Already installed? Skip this. Otherwise install it with the
  [Determinate Nix installer](https://docs.determinate.systems/), then open a
  new terminal:

  ```sh
  curl --proto '=https' --tlsv1.2 -sSf -L https://install.determinate.systems/nix | sh -s -- install
  ```

- **GitHub login**, so the agents can open pull requests. Already logged in
  with any `gh` (from Nix, Homebrew or elsewhere)? Skip this: every `gh` shares
  the same stored login. Otherwise log in, no `gh` install needed:

  ```sh
  nix run "nixpkgs#gh" -- auth login
  ```

## Quickstart: try it

1. Start it from your own project, the git repository you want the agents to
   work on. One line, nothing to clone: Nix fetches and builds it from GitHub.
   The first launch asks you to log in to Claude:

   ```sh
   nix run "github:ILIYANGERMANOV/nixos#claude-kategory"
   ```

   Keep the quotes: zsh, the macOS shell, treats `#` as a special character.

2. Give `/engineer` one task:

   ```text
   /engineer <task: what you want changed>
   ```

   It researches, asks you each decision as a question, builds the change
   through subagents, reviews it and hands back a pull request with green
   CI.

## Install for good

Liked it? Put `claude-kategory` on your `PATH`, then start it from any
project:

```sh
nix profile add "github:ILIYANGERMANOV/nixos#claude-kategory"
claude-kategory
```

To remove it: `nix profile remove claude-kategory`.

## What you get

The skills to run, `/engineer` first:
[Where to start](harness/README.md#where-to-start).

It is built for the author's headless "software factory" server. On a laptop
the factory-only parts do not apply: `/10x-engineer`, push notifications and
PR-activity wake-ups.

## What you can change

- **Yours, kept across launches:** login, `settings.json` (`/model`,
  `/config`), plugins and MCP servers (`/mcp`, `claude-kategory mcp add ...`).
- **Set by Nix on every launch:** the harness skills, roles and `CLAUDE.md`
  (rewritten on disk), and its hooks and guards (passed from the Nix store).
  Agents read the skills, roles and `CLAUDE.md` without a prompt but never
  edit them without asking. The rest of the dir (MCP secrets, history,
  transcripts) still asks before an agent reads it.

## Update

New commits land on `main` often. One command takes the latest:

| You use | Update with |
|---|---|
| Install for good | `nix profile upgrade --refresh claude-kategory` |
| Quickstart | `nix run --refresh "github:ILIYANGERMANOV/nixos#claude-kategory"` |

`--refresh` makes Nix check GitHub again. Without it Nix may reuse a cached
copy for up to an hour and stay on an old version.

## OpenCode: opencode-kategory

> [!NOTE]
> Early. The skills, roles and hooks are there, with a few gaps: see
> [Known gaps](#known-gaps).

`opencode-kategory` is the same harness in [OpenCode](https://opencode.ai),
on DeepSeek models. Same skills, same roles, same `state` program.

### Run it

Set your DeepSeek key, then start it from your project:

```sh
export DEEPSEEK_API_KEY=<your key>
nix run "github:ILIYANGERMANOV/nixos#opencode-kategory"
```

Every skill is also a command. Arguments pass through to `opencode`. Run one
headless, with no UI:

```sh
opencode-kategory run --command engineer "<task>"
```

In a CI runner such as GitHub Actions, use the headless flavor below.

### Headless

`opencode-kategory-headless` is for a run with nobody there, such as a CI job:

```sh
export DEEPSEEK_API_KEY=<your key>
nix run "github:ILIYANGERMANOV/nixos#opencode-kategory-headless" -- \
  run --auto "<prompt>" </dev/null
```

- `--auto` allows what would otherwise wait for a yes. Use it only where the
  runner is the sandbox.
- `</dev/null`: `run` reads stdin to its end when it is not a terminal.
- The lead answers every question itself with its recommended option, its
  subagents' questions too. It records each answer with `state`.
- It never ends its turn while work remains. It waits for workers and CI in
  the foreground.
- Its final text lists every decision (question, answer, why) and every
  action: commits, pull requests, reviews posted.
- OpenCode's question tool is off.
- The same hooks run as in `opencode-kategory`: see
  [Permissions](#permissions).
- Its data, state and cache live in `~/.opencode-kategory-headless`.

### Review

`review` (binary `opencode-kategory-review`) is the headless flavor for a
pull request review in CI:

- It has no browser QA (Playwright, Chromium, ffmpeg). Its closure is about
  820 MiB instead of 2.9 GiB, so a cold CI runner fetches less.
- It sets `OPENCODE_DISABLE_PROJECT_CONFIG=1`. The reviewed repo's
  `opencode.json`, `.opencode/`, root `AGENTS.md` and root `CLAUDE.md` do
  not load. The flavor's `instructions` entry for `CLAUDE.md` then looks
  only in the config dir, not the repo. An `AGENTS.md`
  in a subdirectory still loads once an agent reads a file there: OpenCode
  checks no flag for it.
- Its data, state and cache live in `~/.opencode-kategory-review`.

The flake also exports `state`, the event log of every flow, for a runner
without the harness: `nix run "github:ILIYANGERMANOV/nixos#state"`. The
`review` flavor keeps its store under its own state dir, so point `state`
there to read a review run:

```sh
XDG_STATE_HOME="$HOME/.opencode-kategory-review/state" \
  nix run "github:ILIYANGERMANOV/nixos#state" -- report review --pr <pr url>
```

It exits 0 once the run finished, and 3 while it is unfinished or no run
exists. `--json` and `--markdown` pick the format.

#### Example: review pull requests in GitHub Actions

Call the reusable workflow
[`.github/workflows/pr-review.yml`](../.github/workflows/pr-review.yml) from
your repository. Store your model provider's key as the secret
`LLM_API_KEY`, then add:

```yaml
name: PR review

on:
  workflow_dispatch:
    inputs:
      pr:
        description: PR number to review
        required: true

permissions: {}

jobs:
  review:
    # A called workflow can only lower these, never raise them.
    # Its review job drops to read-only. Only the post job writes.
    permissions:
      contents: read        # checkout of the PR head
      pull-requests: write  # the post job's one review comment
      issues: read          # linked issues as review context
    uses: ILIYANGERMANOV/nixos/.github/workflows/pr-review.yml@<full 40-char sha>
    with:
      pr: ${{ inputs.pr }}
      # Optional:
      fuel: max                   # low | balanced | max; caps reviewers, never skips a stage
      lead-model: <model id>      # default: DeepSeek Pro
      worker-model: <model id>    # default: DeepSeek Flash
      noise: |                    # more files to skip, gitattributes globs
        fixtures/
        *.pb.go
      cachix-name: your-cache     # a Cachix cache to pull from
      cachix-push: true           # and push to; needs a write token
      extra-nix-config: |         # other caches, read-only
        extra-substituters = https://cache.example.org
        extra-trusted-public-keys = cache.example.org-1:<key>
      runner: ubuntu-24.04-arm    # the review job's runner; default ubuntu-24.04
      budget-minutes: 60          # the review job's timeout; default 120
      debug: true                 # a live log, and OpenCode's data, redacted
    secrets:
      api-key: ${{ secrets.LLM_API_KEY }}
      cachix-auth-token: ${{ secrets.CACHIX_AUTH_TOKEN }} # optional
```

- Pin `@<sha>` to a full commit. It also pins the review tool: the workflow
  runs `nix run github:ILIYANGERMANOV/nixos/<sha>#review`. The latest one:
  `git ls-remote https://github.com/ILIYANGERMANOV/nixos refs/heads/main`.
- `fuel` defaults to `balanced`. `max` runs more review lanes and allows more
  reviewer slots; `low` allows the fewest. No Fuel skips a stage. The lanes
  each Fuel locks are
  [`lockedReviewers`](../programs/agents/kernel/src/State/Review/Seed.hs);
  the caps are in
  [GUARDRAILS: Fuel and caps](harness/GUARDRAILS.md#fuel-and-caps).
- The models are `provider/model`. One key serves both, so their providers
  must match: `deepseek`, `anthropic`, `openai` or `openrouter`.
  `lead-model` defaults to `deepseek/deepseek-v4-pro`, `worker-model` to
  `deepseek/deepseek-flash`.
- The workflow reads the run's end with `state report review`, as
  [above](#review). While the run is unfinished it resumes the lead's
  session, at most twice, then fails.
- The review skips noise: lockfiles, snapshots, `node_modules/`, `vendor/`,
  `*.min.js` and the like, and what your base branch's `.gitattributes`
  marks `linguist-generated`, `linguist-vendored` or `review-noise`. A
  `-linguist-generated` there keeps a default out. `noise` adds globs, one
  gitattributes pattern per line; `dir/` means the files under it. A line
  with a space or a leading `!` is refused. Files that run, such as
  `gradlew`, are never skipped by default. Nor is a file the pull request
  adds: only your `.gitattributes` and `noise` skip those.
- The workflow checks out the pull request with its whole history and
  installs Nix itself. Your dev shell is not used.
- Caches: `cachix-name` for a Cachix cache it pulls from, and pushes to
  with `cachix-push: true` and a write token. A private cache needs at
  least a read token. `extra-nix-config` for other caches, read-only.
  Defaults: `cachix-name` empty (no Cachix), `cachix-push` false,
  `extra-nix-config` empty. The secret `cachix-auth-token` is optional.
- `runner` is the review job's runner label. Use a Linux runner, x64 or
  arm64, that is ephemeral: the agents run the pull request's code on it. The
  post job stays on `ubuntu-24.04`. A label no runner serves leaves the job
  queued.
- One review of a pull request runs at a time. A second dispatch waits.
- `budget-minutes` is the review job's timeout, at least 11. The build and
  the review step time out first, the review 5 minutes before the job, so
  a stuck review fails the job and posts nothing. The review step sets
  `REVIEW_DEADLINE`, its end in seconds since the epoch.
- Reviewers can `git fetch` a private repository: the review job's
  read-only token serves git.
- It posts one review on the reviewed commit: a summary with the verdict,
  plus inline comments. It never approves. A second run on the same commit
  posts nothing.
- Each run uploads the artifact `pr-review-<pr>-<attempt>` for 14 days: the
  run store, the lead's notes, `review.json`, `review.md` and `run.log`, the
  agents' output, kept out of the job log unless `debug` is on. The key and
  the tokens are replaced by `*` first.
- `debug: true` shows the review lead's output live in the Review step's log.
  It can stay quiet for minutes while reviewers run: their output is not in
  it. **On a public repository anyone can read that log, and only GitHub's
  secret masking covers it**, which misses a key an agent re-encodes. The
  step's own warnings and errors show there as plain text.
- `debug: true` also uploads `pr-review-debug-<pr>-<attempt>`, redacted the
  same way: OpenCode's database and logs, the kernel's bindings and
  `models.tsv`, each session's model, tokens and cost. It holds the
  transcripts, so it is kept 1 day on a public repository and 14 on a
  private one.
- A pull request from a fork is skipped with a notice.

> [!WARNING]
> The review reads the pull request's code, and every shell it runs sees
> the model key.
>
> - The `review` job holds the key and a read-only token. Only the `post`
>   job can write, and it holds no key and never checks out the pull
>   request.
> - A pull request can change `.opencode/`, `opencode.json` or `AGENTS.md`.
>   OpenCode loads them, and plugins are code. `review` sets
>   `OPENCODE_DISABLE_PROJECT_CONFIG=1`, which skips them and the root
>   `AGENTS.md`. Set it yourself with any other flavor.
> - An `AGENTS.md` in a subdirectory still loads, so a pull request can
>   steer its own reviewer by adding one.
> - The review reads the repo's rules from the pull request's head, so a
>   pull request can rewrite the rules it is judged by
>   ([#793](https://github.com/ILIYANGERMANOV/nixos/issues/793)).
> - Never run it on `pull_request_target` with a fork's code: that runs its
>   code with your secrets. The workflow skips forks for this reason.
> - Anyone who can push or comment can inject instructions, and an agent's
>   shell can read the key from its process. Use a low-limit key made for
>   reviews only.
> - The Cachix token is readable too. With a write token, an injected agent
>   can push paths to your cache that your other builds then pull. Prefer a
>   read token and `cachix-push: false`.
> - The artifact upload runs later in the same `review` job, with the
>   runner's artifact and cache token. An injected agent could rewrite that
>   step through `$GITHUB_ENV` or the action's files, and poison the
>   repository's Actions cache.

The review's other gaps are under [Known gaps](#known-gaps).

### Models

| Who | Model |
|---|---|
| Lead | `deepseek/deepseek-v4-pro` |
| `checker`, the one role with a tier | `deepseek/deepseek-flash` |
| Every other role | its spawner's model |

In `review`, `KATEGORY_LEAD_MODEL` sets the lead roles' model and
`KATEGORY_WORKER_MODEL` every other role's. The workflow sets them from
`lead-model` and `worker-model`.

`--model`, a project `opencode.json` or `.opencode/opencode.json` wins over
the lead's model. The roles keep theirs.

### Isolation

- OpenCode's own data, state and cache live in `~/.opencode-kategory`.
- It never reads `~/.claude`, `~/.agents` or `~/.config/opencode`.
- Its config is read-only dirs in the Nix store: the harness config and an
  empty global config dir. So OpenCode installs no npm package on launch.
- Your project's `CLAUDE.md` still loads. It stacks with an `AGENTS.md`.
- Shells it runs get your own config, data and cache dirs back. So `gh` and
  `git` use your login and config.
- `state` keeps its own `kernel-v2.db`, in
  `~/.opencode-kategory/state/state/kernel-v2.db`. Sharing one with
  `claude-kategory` is a follow-up.

### Permissions

- Each role may use only the tools it needs. Everything else is denied.
- The same hooks as `claude-kategory` run, through a plugin: the kernel's
  gate, the guards and hand-back recording. Both flavors run them, the
  headless one too. A hook's deny fails the tool call with its reason.
- Outside the project, every agent may use `/tmp/**`, `~/.10x/**` and
  `/nix/store/**` without asking.
- A skill marked `disable-model-invocation` (such as `grilling`) runs only as
  its command. The model cannot invoke it.
- The lead's instructions reach the lead's session only. A subagent gets its
  role's own, and every session the OpenCode tool glossary.
- A role that may spawn also has `spawn_agents`, the plugin's spawner. In a
  run whose spawns it starts (`state next --json` says `"spawning":
  "spawner"`), it starts every agent the ready list holds at once, and asks
  again as each one ends. It aborts a child at the list's deadline. Each
  child's start and hand-back reach the hooks as a task's would.

A project's own OpenCode config (`.opencode/`, `opencode.json`) loads and
runs, plugins too. So a pull request that changes it runs that change. A later
review pipeline must treat it as code under review. OpenCode can skip it with
`OPENCODE_DISABLE_PROJECT_CONFIG`. Only `review` sets it.

### Known gaps

- **Hooks differ from Claude Code's in places.**
  - A subagent's start is its first message. Its stop is its result reaching
    its caller. A subagent's last reply is its hand-back.
  - The context guard acts only once OpenCode has reported a model call's
    tokens.
  - A tool call that fails runs no after-hook.
  - `opencode debug agent --tool` runs no tool hook.
  - A subagent from an earlier OpenCode run, resumed by its task id, counts
    as a lead.
  - OpenCode writes no transcript file. A session has no `transcript_path`
    and no transcript artifact.
  - The adapter reports no `launch_dir`: a run has no origin, so a relay
    would start its successor in the run's worktree. OpenCode never relays.
  - A subagent's tokens count only the model calls this OpenCode process
    saw.
  - A span names no `response_model`. OpenCode's message `modelID` is the
    model it asked for, not the one the provider says answered.
  - No hook runs when a request fails for good or a session ends: OpenCode
    sends neither `agentError` nor `sessionEnded`.
  - A stop sends no retry waits: its `waits` is always empty.
  - The lead keeps the agent its first message ran as. Switching agents
    later in the TUI does not change its `lead_role`.
- **`~/.opencode` is always read.** OpenCode has no switch to turn it off.
- **A writable `.opencode/` costs an npm install.** OpenCode runs
  `npm install @opencode-ai/plugin` in every config dir it can write: a
  project's `.opencode/` or `~/.opencode`, where one exists. Online that
  takes seconds. Offline it waits about 70 seconds. In GitHub Actions, cache
  that dir's `node_modules` or make the dir read-only.
- **Headless answers log as the user's.** `state` has no answerer but the
  user, so the headless lead's own answers are recorded as `by: user`. Its
  final text names them as its own. A `review` run is the exception: its
  lead sits on the review lead rung, which answers every question itself
  and never asks the user
  ([GUARDRAILS](harness/GUARDRAILS.md#who-answers-which-question)).
- **The review is small at `low` Fuel.** Its reviewer slot cap is small.
  Every locked lane reviews every shard, so a big pull request gets few
  shards.
- **The review's agent can read the Cachix token.** With `cachix-name`
  set, the token sits in HOME, and every shell the agent runs can read it.
  The artifact redacts it, but the agent can still send it out. See the
  [warning](#example-review-pull-requests-in-github-actions) above.
- **The review is not yet proven in a live run:**
  - `job.workflow_sha`, which pins the tool. github.com has it; GitHub
    Enterprise Server does not, and the workflow then fails at once.
  - The resume of an unfinished run with `--continue`.
  - How often GitHub refuses the inline comments (HTTP 422). The post job
    then posts once more with each comment on its last line, if one spans
    lines. After a second refusal it puts each comment in the summary.
  - Whether OpenCode runs the reviewers in parallel. The kernel lets it:
    see [ADR 0025](adr/0025-review-shards-on-the-work-graph.md).
- **Missing tools.** No agent can stop another. No push notifications or
  PR-activity wake-ups: those steps are skipped.
- **macOS.** Shells get `XDG_CONFIG_HOME` set. A tool that reads `~/Library`
  when it is unset reads `~/.config` instead. `gh` and `git` read `~/.config`
  either way.

## Disclaimer

> [!WARNING]
> - **Use at your own risk.** This is a personal, experimental setup, provided
>   "as is", with no warranty of any kind. See the [LICENSE](../LICENSE).
> - **No liability.** The authors are not liable for any damage, data loss,
>   leaked data, costs or other harm from using it.
> - **It can leak your data.** The agents read files, run commands and use
>   the network on your machine. What they read can be sent to Anthropic, to
>   GitHub and to any MCP server you add.
> - **Not security-audited.** The guards are best effort and can miss
>   things. Do not run it on machines or repositories holding secrets or data
>   you cannot afford to expose.
> - **It stores data locally.**
>   - The `state` program keeps run logs, questions, answers, decisions and
>     state in a local SQLite database, `~/.local/state/state/kernel-v2.db`
>     (`$XDG_STATE_HOME/state/kernel-v2.db` when set). An older `kernel.db`
>     beside it stays as it was: `state` no longer opens it.
>   - Claude Code keeps your login, transcripts, settings and MCP servers in
>     `~/.claude-kategory`.
>   - Helper files go in `/tmp`, `~/.10x` and git worktrees inside your
>     repositories.
>
> By running it you accept these terms.
