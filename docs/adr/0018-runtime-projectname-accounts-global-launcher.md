# Accounts work with a runtime projectName; ship a global `slop` launcher

ADR-0014 scoped Accounts to a concrete `projectName` and refused
`accounts + placeholder` at eval, because the placeholder launcher resolved only
the projectName placeholder, never the Account one. That forecloses the
workflow this fork wants: one global command — `slop work` / `slop personal` —
runnable from any directory, with per-directory project isolation derived from
`$PWD`.

## Decision

- Teach the placeholder launcher path to resolve **both** placeholders, then
  lift the eval assert so `accounts` may coexist with the
  `__SLOP_ENV_PROJECT_NAME__` placeholder. A new `placeholderAccountLaunchPrep`
  resolves+validates the Account (deny-by-default, unchanged), derives a
  sanitised `PROJECT_NAME` from `$PWD` (or `NIX_SLOP_DEV_PROJECT_NAME`), and runs
  two slash-anchored seds over the jailed launcher — one for
  `/projects/__SLOP_ENV_PROJECT_NAME__`, one for `/__SLOP_ENV_ACCOUNT__`. Both
  placeholders are already baked into the jailed binary (cfgDir +
  `accountSessionSuffix`, and `accountCredFile`), and slash-anchoring leaves the
  dash-form write-text SOURCE store names untouched.
- Ship a global `slop` command (`lib/slop-env/slop-command.nix`, exposed as
  `lib.slopEnv → mkSlop`): `slop <account>` runs jailed claude under that
  Account from any directory; `slop --shell <account>` runs the restricted
  jail-shell escape hatch. Delivered NixOS-first via the `programs.slop` module
  (`nixosModules.slop`).
- The per-project template (ADR-0014's concrete-projectName path) is **kept**
  for projects that want a pinned name and bespoke skills/packages.

## Considered Options

- **Keep ADR-0014's restriction; require a per-project flake everywhere.**
  Rejected: defeats "run from any directory"; a fresh clone or scratch dir would
  have no agent until templated.
- **A `slop` wrapper that uses a fixed projectName per account** (ignore `$PWD`).
  Rejected: collapses every directory under one account into a single shared
  session/state root — the opposite of per-project isolation.
- **Generate the launcher from scratch in the `slop` script** (no baked
  placeholder). Rejected: re-implements the sed/validation/bootstrap logic the
  `linux.nix` launcher already proves and the tests pin.

## Consequences

- Supersedes ADR-0014's "Accounts require an explicit projectName /
  zero-touch keeps single-credential" consequence (see the annotation there).
  The no-Account zero-touch path is otherwise unchanged.
- The prebuilt `apps.*` in this flake still build from `mkBins {}` with no
  accounts (a prebuilt app cannot carry a consumer registry) — accounts arrive
  only via a consumer-built bin (the `slop` command, the module, or a template),
  so the "prebuilt app = single-credential" property holds.
- Deny-by-default Account resolution is intact: with `defaultAccount = null`,
  `slop` with no account (or `NIX_SLOP_DEV_ACCOUNT` unset) refuses before any
  state dir is touched. The Account name-charset assert is retained.
- The concrete-projectName and no-account launchers stay byte-identical; the new
  behaviour is gated on `usesPlaceholder && accountsActive`, a region the eval
  assert previously made unreachable.
