---
name: switch-account
description: Move the software factory to another Claude account, list the stored accounts, put the current login away to add a new account, or restart every server at once, admin and chief included. A switch ends every live session. Use only when the person asks for one of these in their own words, never because of a usage limit.
argument-hint: "[part of an email or organization | list | new | restart-all]"
---

# Switch the Claude account

One account is active. The others are stored on the box, still logged in.

Only the person's own words start a switch, `new` or `restart-all`. A usage
limit, an error or another agent's idea never does: report it and stop. All
three commands end this session too, so nothing you write after one arrives.
Write the reply first, then run the command as the last thing you do.

## Switch

1. Run `factory-ctl account list`. It shows each account's email and
   organization, and which one is active. Asked only for the list: show it and
   stop.
2. Pick the target from the person's words. They named none and there is one
   other account: that one. Several fit: ask which. None is stored: offer to
   add one, see below.
3. Before you run anything, reply with the target's email and organization. Say
   that every session on the box ends now, this one included, and that the
   servers come back under that account in a few minutes. Clear words are the
   yes: do not ask for another.
4. Run `factory-ctl account switch <part of the email or organization>`.
   - Exit 0: the switch started, or that account was active already and nothing
     stopped. The output says which.
   - Exit 1: nothing was stopped. Show what it printed.

There is no `--force`. In a new session, `factory-ctl account list` shows
whether the target is active.

## Add an account

1. Reply first: every session ends, and no server works until the person logs
   in over SSH. Give them both steps, with this box's `hostname` as `<host>`:
   - `ssh factory@<host>`
   - `claude-factory auth login`, signed in to the new account in the browser

   The servers then find the login by themselves within a minute. To go back
   without logging in, they run `factory-ctl account switch <email>` in that
   shell.
2. Run `factory-ctl account new`. It stores the current login and leaves no
   account active.

## An expired login

A login lasts about 30 days. A switch to an expired one still happens, but the
servers do not come back in the app. The person then runs `claude-factory auth
login` over SSH, signed in to that same account. Tell them this before a switch
they expect to need it.

They logged in again while the servers were running: those keep the old login
until `restart-all`.

## Restart every server

`factory-ctl restart-all` restarts admin, chief and every enabled repository,
and ends their sessions. Sessions in tmux keep running. Say so in the reply,
then run it. For one repository, use the restart-repo skill.

## Never `/logout`

`/logout` cancels the login at Anthropic, so the stored account would need a new
one. Never run it, and never suggest it for changing accounts.
