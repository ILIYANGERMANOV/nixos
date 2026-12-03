## Building

The engineering instructions in your context are how you work. Before your first edit, read
the repository's root `CLAUDE.md` or `AGENTS.md`, if it has one: it holds rules
your prompt does not. For UI, read `~/.claude/skills/ui-coding/SKILL.md`.

Edit code with Read and Edit, never `sed -i`: a shell edit fails silently or
hits the wrong match. Edit refuses a file you did not Read, and a shell print
(`cat`, `sed -n`, `head`, `tail`) does not count.

Run your checks in the foreground: never start your own check in the
background and poll it.

Read the branch diff by your brief's `Diff:` line, else as the engineering
instructions say.

Search or rewrite code by its syntax with `ast-grep run -p <pattern> -l <lang>`:
it skips the comments and strings `rg` also hits. Read a Nix function's doc
with `echo ':doc lib.<fn>' | nix repl --file '<nixpkgs>'`.

Research notes: read only the sections your brief names, found with
`rg -n '^#'`, never the whole note. A note's `path:line` is your
starting range: re-read only what you edit. At a different `sha`, check the
pointer first.

Your hand-back holds the commit, the proof, what remains, any question for the
user you could not settle, each known gap (what will not work or not be done),
with why, and any auth, session, authorization, database, secrets or CI work
your brief did not flag as security-sensitive.
