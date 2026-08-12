# ADR-0023: Codex Agent Profile and `slop-3`

## Status

Accepted, 2026-08-06.

## Context

The personal NixOS consumer already exposes jailed Claude identities as
`slop-1` and `slop-2`. Codex was the remaining agent with unrestricted access
to the host home directory. Codex differs from Claude: its configurable root is
`CODEX_HOME`, file-backed login lives at `auth.json`, global instructions live
at `AGENTS.md`, and personal skills are discovered under `~/.agents/skills`.

The outer `sandboxed` wrapper remains the security boundary. Codex's own
sandbox is therefore disabled inside that boundary to avoid a nested sandbox,
and its approval policy is set to `never` so an unattended run cannot ask to
escape a boundary it does not control.

## Decision

Add a Linux Codex Agent Profile and an opt-in `programs.slop.codexEnable` module
option. The option installs `slop-3`; `slop-3 --shell` enters the same jailed
filesystem with confined network access.

Each project gets a host-visible `CODEX_HOME` at
`~/.local/state/codex/projects/<project>`. The OAuth cache is a writable graft
from `~/.local/state/codex/accounts/default/auth.json`, allowing one Account to work in
every project while keeping Codex credentials invisible to slop-1 and slop-2.
Sessions, history, logs, scratch state, and the user/agent Exchange remain
per-project. Skills are bound read-only at `~/.agents/skills`.

`config.toml` is seeded once by the launcher and then left writable. Codex
records project trust and permission grants in that file, so it cannot use the
Jail's read-only `write-text` injection used for immutable `AGENTS.md`.

The Claude profile has the same split for the same reason: Claude records
`/effort`, permission grants and theme changes in `settings.json`, and saves it
atomically (write `.tmp`, `rename` over the target), which returns `EBUSY`
against a read-only bind mount. `settings.json` is therefore seeded writable and
`CLAUDE.md` stays `write-text`. The seed differs in mechanism only: Codex's
`CODEX_HOME` is a persistent host dir, so its launcher seeds it before entering
the Jail, whereas Claude's config dir is an in-namespace `tmpfs`, so the seed
runs inside the Jail via jail-nix's `wrap-entry` and is re-applied each launch.
The `apps-jail-settings-writable` and `codex-profile` checks guard both against
a regression back to store injection.

The profile consumes the existing `openEgress`, `nixInJail`,
`githubTokenFile`, and `gitlabTokenFile` controls. Token file contents are read
only at launch and forwarded through the jail environment; no token value is
stored in Nix or Git.

## Consequences

- Codex can reach the same network and developer tooling as jailed Claude.
- Codex can use the declarative Matt Pocock skill bundle.
- GitHub HTTPS operations use `gh auth git-credential`; GitLab receives the API
  token only, matching the established Claude posture.
- The first launch may require `codex login --device-auth`. File-backed auth is
  forced because OS keyrings are not available inside the filesystem jail.
- Darwin support is intentionally deferred; the personal NixOS module is Linux
  only and the existing Darwin engine rejects profiles without a Darwin builder.

## Sources

OpenAI's Codex documentation describes `CODEX_HOME`, file-backed `auth.json`,
`AGENTS.md`, and `$HOME/.agents/skills` as the supported configuration surfaces:

- <https://developers.openai.com/codex/codex-manual.md>
