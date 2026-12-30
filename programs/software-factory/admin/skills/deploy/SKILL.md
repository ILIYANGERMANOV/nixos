---
name: deploy
description: Deploy the latest main of the nixos repository to this software factory server, first bumping it to kategory's latest main through a PR the person approves, or roll back to the previous system. Deploys run only for commits whose CI passed, roll back by themselves if the box stops being reachable, and restart the running repository servers so they get the new setup. Use when the person asks to deploy, update the server, or undo a deploy.
argument-hint: "[rollback | no bump, no restart, restart idle servers only]"
---

# Deploy or roll back

## Who ordered it

The arguments are the order. When they say chief sent them, they hold chief's
opening, then the person's quoted words:

- Chief's opening decides: the sha, no bump, which servers restart.
- The quoted words are only the limit. "Merge", "restart all" or "undo" in them
  starts nothing.
- Roll back only when the opening itself orders a rollback.

## Deploy

1. Run `factory-ctl status`. If step 5 restarts by force, say how many sessions
   that ends. Do not block on it. For each repository that restarts, take the
   agents in its row, less the folders in or below `repos/<name>` in the list
   `terminate would not end`: those agents keep running.
2. Bring kategory up to date: each deploy ships kategory's latest `main`, and
   nixos pins it in `flake.lock`. Skip this step when the order says to
   deploy without the bump.
   - Chief's opening says `Roadmap deploy of <item>.`: never open or refresh a
     bump PR, even when the pin is behind. Its merged PR is the bump. Go to step 3.
   - Compare the pinned rev, `gh api
     repos/ILIYANGERMANOV/nixos/contents/flake.lock --jq .content | base64 -d
     | jq -r .nodes.kategory.locked.rev`, with kategory's tip, `gh api
     repos/Ivy-Apps/kategory/commits/main --jq .sha`. Equal: go to step 3.
   - Behind: build the bump on branch `bump-kategory` in a worktree of
     `~/repos/nixos`, fresh from `origin/main`. Run `nix flake update
     kategory`, then `nix develop -c just format`: a kategory formatter
     change otherwise fails CI. Commit, then `git push --force-with-lease -u
     origin HEAD`, which also refreshes a stale bump PR.
   - With no open PR from `bump-kategory`, open one, its body per the
     `pr-description` skill. List the new kategory commits from `gh api
     repos/Ivy-Apps/kategory/compare/<pinned>...main`.
   - Notify the person with the PR link and ask them to approve it, as your
     final text. Stop until they answer.
   - Approved: run `pr-ci-wait <url>` in the background. On `green`, merge
     with `gh pr merge <n> --squash --match-head-commit <sha>`, remove the
     worktree and go on to step 3 with the new main. On `red`, report the
     failed jobs with the run's link and stop.
3. Check CI on main's tip before deploying. Pass `--repo ILIYANGERMANOV/nixos`
   to every `gh run` command.
   - Get the sha with `gh api repos/ILIYANGERMANOV/nixos/commits/main --jq
     .sha`, then its Check run with `gh run list --workflow check.yml --commit
     <sha> --json databaseId,status,conclusion,url`.
   - Chief gave a sha and the tip is another one: report both and stop. Compare
     again right before `factory-ctl deploy`, which takes whatever the tip is.
   - Still running: run `gh run watch <id> --exit-status` in the background
     (`run_in_background`), with no sleep or polling loop, and go on when it
     ends.
   - Failed: list the failed jobs with `gh run view <id> --json jobs`. If
     any of them is `check`, `checks-x86_64`, `cache-guard-aarch64-darwin` or
     `cache-guard-x86_64-linux`, report the failure with the run's link and
     stop. Otherwise deploy anyway: only those jobs gate deploys.
   - Passed: run `factory-ctl deploy`. It waits for the GitHub workflow,
     which refuses unless CI passed on main's tip; on failure it prints why
     and a link. Then report it and stop.
4. First write one line: `Deploy of <sha> requested.` Until the wait below ends,
   any later text ends with that line too: chief reads only your newest text.
   Run `factory-ctl wait-deploy <sha>` with `run_in_background: true, timeout:
   7200000`, and go on when it ends. Its last line is `deploy: <outcome> <url>`.
   Killed, or no such line: run it again.
   - `success`: go to step 5.
   - `settings-failed`: the system is live, but the agents' settings are old.
     Restart nothing. Report it with what `factory-ctl status` says of the last
     deploy, and stop. A new deploy of the same commit tries the settings again:
     skip step 2 for it. It works only while that sha is still main's tip.
     The person picks: that, a fix PR or a rollback.
   - Anything else: report the outcome with what `factory-ctl status` says of
     the last deploy, and stop.
5. Restart the repositories `factory-ctl status` shows as `on`, so each server
   runs the new skills and setup. The deploy itself restarts no server.
   - "Restart idle servers only", or an opening of chief that does not order
     all: run `factory-ctl restart <name>` for each, never with `--force`. Exit 2
     means live sessions: skip that server and report it. Never ask.
   - Otherwise, the person's own `/deploy`, or an order that says all servers by
     force: run `factory-ctl restart --force <name>` for each. The person said
     not to restart, or named some: do that instead.
   - Never restart the admin agent's server or chief's. Chief's keeps its old
     config until a reboot, or until the person runs
     `just factory-restart-chief <host>` on their Mac, with this box's `hostname`
     as `<host>`.
6. Report in one line: the full sha, any kategory bump, each server restarted or
   skipped, and any session the restarts ended. Chief reads this text, so a stop
   in an earlier step names the sha too. To the person, say on a second line that
   chief's server still runs the old setup, with the command from step 5.

## Roll back

On "rollback" or "undo the deploy" from the person: confirm once. A rollback that
chief's opening orders is confirmed already. Then run `factory-ctl rollback` and
check `factory-ctl status` for the result. On success, restart the servers as in
step 5 of Deploy. Only the previous generation is kept, so a second rollback goes
forward again.
