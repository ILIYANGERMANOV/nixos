---
name: deep-security
description: The DEEP security checklists of a code review - common attacks, CI, auth, databases and secrets - each with its greps and checklist. Read by path at the sensitive tier, when the review-lead's routing table names a reference.
disable-model-invocation: true
---

# Deep security

Five checklists for a sensitive diff, read at DEEP depth after the Blockers
sweep. The review-lead's routing table says which apply: `common-attacks.md`
always, the others when a row matches. Read only the ones it names, each
once, from `references/` beside this file.

| Reference | Covers |
|---|---|
| `references/common-attacks.md` | the OWASP Top 10 and CWE Top 25 as a diff shows them: injection, browser-side, server-side requests and files, supply chain, crypto, abuse and races |
| `references/ci-security.md` | workflow triggers, expression injection, permissions and tokens, secrets, pins, caches and artifacts, runners and Nix |
| `references/auth.md` | authorization, authentication, sessions and cookies, tokens, OAuth and OIDC, CSRF and CORS |
| `references/database.md` | query injection, mass assignment, tenant and row isolation, locking migrations, data exposure |
| `references/secrets.md` | secrets in logs, URLs, client bundles, build artefacts, files and processes; sops rules; exposure response |

Each one runs its greps on `$D/diff` first, then walks its checklist. A hit
you cannot refute is a blocker, as the Blockers text in your instructions
says.
