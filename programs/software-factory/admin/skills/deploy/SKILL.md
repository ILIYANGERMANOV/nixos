---
name: deploy
description: Deploy the latest main of the nixos repository to this software factory server, first bumping it to kategory's latest main through a PR the person approves, or roll back to the previous system. Deploys run only for commits whose CI passed, roll back by themselves if the box stops being reachable, and restart every running repository server so it gets the new setup. Use when the person asks to deploy, update the server, or undo a deploy.
argument-hint: "[rollback]"
---

# Deploy or roll back

## Deploy

1. Run `factory-ctl status`. If repositories have live sessions, say how many
   and that step 5 ends them. Do not block on it.
2. Bring kategory up to date: each deploy ships kategory's latest `main`, and
   nixos pins it in `flake.lock`. Skip this step when the person said to
   deploy without the bump.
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
   - Still running: run `gh run watch <id> --exit-status` in the background
     (`run_in_background`), with no sleep or polling loop, and go on when it
     ends.
   - Failed: list the failed jobs with `gh run view <id> --json jobs`. If
     any of them is `check`, `checks-x86_64`, `cache-guard-aarch64-darwin` or
     `cache-guard-x86_64-linux`, report the failure with the run's link and
     stop. Otherwise deploy anyway: only those jobs gate deploys.
   - Passed: run `factory-ctl deploy`. It waits for the GitHub workflow,
     which refuses unless CI passed on main's tip; on failure it prints why
     and a link.
4. The server picks the deployment up within a minute and builds it, which can
   take several minutes. Check `factory-ctl status` every minute or two until
   the last deploy shows `success` or `failure` for the new commit.
5. On `success`, run `factory-ctl restart --force <name>` for every repository
   `factory-ctl status` shows as `on`, so each server runs the new skills and
   setup. The deploy itself restarts no server. Skip this step when the person
   said not to restart; restart only the ones they named, if they named any.
   Never restart the admin agent's server or chief's. Chief's keeps its old
   config until a reboot, or until the person runs
   `just factory-restart-chief <host>` on their Mac, with this box's `hostname`
   as `<host>`.
6. Report the deploy, any kategory bump and the restarted servers in one line, naming any session
   the restarts ended. On a second line, say that chief's server still runs the
   old setup, with the command from step 5.

## Roll back

On "rollback" or "undo the deploy": confirm once, then run `factory-ctl
rollback` and check `factory-ctl status` for the result. On success, restart
the servers as in step 5 of Deploy. Only the previous generation is kept, so a
second rollback goes forward again.
