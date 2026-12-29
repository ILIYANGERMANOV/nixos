---
name: switch-account
description: Move the software factory to another Claude account, list the stored accounts, put the current login away to add a new account, help with an expired login, or restart every server at once, admin and chief included. A switch ends every live session. Use only when the person asks for one of these, never on your own because of a usage limit.
argument-hint: "[part of an email or organization | list | new | restart-all]"
---

# Switch the Claude account

One account is active. The others are stored on the box, still logged in.

Only the person's own words start a switch, `new` or `restart-all`. Words of
theirs that chief quotes count, and so does "I hit the limit, switch accounts".
A usage limit, an error or another agent's idea alone does not: report it and
stop.

**Reply, then run.** Those three commands end this session, so nothing you write
after one arrives. In one turn, write the reply as text, then make the Bash
call. Do not end the turn between them. Clear words are the yes: do not ask for
another.

**Exit 1** of any command: nothing was stopped. Show what it printed.

## Switch

1. Run `factory-ctl account list`. Asked only for the list: show it and stop.
2. Pick the target from the person's words.
   - It is active already: say so and stop.
   - They named none, and one other account is stored: that one.
   - None or several clearly fit: show the list and ask which.
   - No other account is stored: offer to add one, see below.
3. Reply: the target's email and organization. Every session on the box ends
   now, this one included. The servers come back in a few minutes: pick that
   account in the Claude app.
4. Run `factory-ctl account switch "<label>"`. A label is an account's full line
   in the list, without the ` - active`: `<email> (<organization>)`. One email
   can be in two organizations.

There is no `--force`. In a new session, `factory-ctl account list` shows
whether the target is active.

## Add an account

1. Run `factory-ctl account list` for the active account's label.
2. Reply: every session ends, and no server works until they log in. Give the
   steps, with this box's `hostname` as `<host>`:
   1. `ssh factory@<host>`
   2. `factory-ctl account list`, until it says that no account is active. A
      login before that can overwrite the current one.
   3. `claude-factory auth login`, signed in to the new account in the browser.
      The servers find it within a minute.
   4. Pick the new account in the Claude app.

   To go back without a login: `factory-ctl account switch "<active label>"` in
   that shell. No account is active: leave this out.
3. Run `factory-ctl account new`.

## An expired login

A login lasts about 30 days. The servers of an expired one do not come back in
the app until the person logs in again.

1. Run `factory-ctl account list`.
2. Reply with the steps for them:
   1. `ssh factory@<host>`
   2. The expired account is stored: first `factory-ctl account list`, until it
      shows that account active. The login then lands on the right account.
   3. `claude-factory auth login`, signed in to that same account.
   4. Servers were running during the login: `factory-ctl restart-all`. They keep
      the old login until then.
3. The expired account is stored: switch to it as above, with these steps in the
   same reply.

## Restart every server

"Restart all servers" can mean the repositories' alone. Unless the person
clearly includes admin and chief, ask which. For repositories, use the
restart-repo skill.

Reply: admin, chief and every enabled repository restart, and their sessions
end, this one too unless it runs in tmux. Sessions in tmux keep running. Then
run `factory-ctl restart-all`.

## Never `/logout`

It cancels the login at Anthropic, so that account would need a new one. Never
run it or suggest it for changing accounts.
