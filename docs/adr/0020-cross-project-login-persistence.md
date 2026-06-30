# Share the Claude login identity across projects per Account

ADR-0014 isolates session state per Account-and-project
(`~/.local/state/claude/projects/<proj>/<acct>/`) while keeping the OAuth
**token** per-Account and cross-project
(`~/.local/state/claude/accounts/<acct>/.credentials.json`, grafted into each
project's config dir). But Claude keeps the login **identity** — `oauthAccount`,
`userID`, `hasCompletedOnboarding` — in `.claude.json`, which is per-project and
seeded to `{}` for each new project directory. So even with a valid shared
token, the first launch in a new project starts logged-out and re-prompts the
OAuth / onboarding flow. With the global `slop <account>` launcher deriving the
project from `$PWD` (ADR-0018), every new directory is a fresh login — constant
friction.

## Decision

- Add an opt-in `shareIdentityFile` arg to `mkBins`/`mkShell` (default `false`)
  and a `programs.slop.shareIdentityFile` option (default `true` — the personal
  "log in once" posture). When true, `.claude.json` is grafted from the same
  shared (single-credential) or per-Account
  (`~/.local/state/claude/accounts/<acct>/.claude.json`) source as the token,
  via the identical `rw-bind` mechanism that already shares `.credentials.json`.
  One OAuth login per Account then carries across every project.
- The launch preambles seed the graft SOURCE (`$_slop_cred_dir/.claude.json`
  per-Account, or `$CLAUDE_SHARED_DIR/.claude.json` single-credential) so the
  bind has a file to bind; when off, they keep seeding the per-project
  `$CLAUDE_CONFIG_DIR/.claude.json` verbatim.
- Per-project isolation of working state is preserved: `sessions/`,
  `history.jsonl`, `todos/`, `shell-snapshots/` etc. stay per Account-and-project
  (they are separate files, not in `.claude.json`). Only the
  identity/onboarding/global-prefs file is shared — and per Account, so
  `personal` and `work` identities never mix.
- Linux-only and gated like `shareCredentialsFile`: sound only where `cfgDir` is
  an ephemeral tmpfs (the symlink/bind is the sole persistence path). Darwin's
  `cfgDir` persists per-project, so it never sets this (and the graft would be
  harmful there, same atomic-write detach reasoning as `shareCredentialsFile`,
  HITL 2026-06-19).

## Considered Options

- **Default `true` in the lib.** Rejected: it would change `.claude.json`
  behaviour for every existing template/app and break the drv byte-eq
  baselines. Default off in the lib keeps the invariant; the personal
  module/example opt in.
- **Seed onboarding flags into a per-project `.claude.json` instead of
  sharing.** Rejected: `oauthAccount` is account-identifying data Claude writes,
  not a static flag to fake; partial-JSON seeding would drift from whatever
  Claude expects across versions. Sharing the real file is closer to vanilla
  Claude (one `~/.claude.json`) and self-maintaining.
- **Share the whole config dir across projects.** Rejected: it would collapse
  per-project session/history isolation, which ADR-0014 deliberately keeps.

## Consequences

- Default (off) is byte-identical to before — verified against the pre-change
  drv baselines for the apps, template, and account paths.
- When on, `.claude.json`'s `projects{}` map (keyed by absolute path) and prompt
  history are visible across all of an Account's projects. This matches vanilla
  Claude behaviour and is acceptable within a single Account; cross-Account
  isolation is unchanged (separate per-Account files).
- The token (ADR-0014) and the identity (this ADR) now share the same per-Account
  cross-project home, so a single `slop <account>` login is reused everywhere.
