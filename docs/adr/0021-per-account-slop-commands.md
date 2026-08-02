# One `slop-<account>` command per Account, as an alternative to `slop <account>`

ADR-0018 made the Account a positional argument: `slop personal`, `slop work`.
Paired with `defaultAccount = null` that guarantees the identity is always
*stated* — but it does not guarantee it is *correct*. `slop work` in a personal
repo is a well-formed command, and the mistake surfaces only after the agent has
already authenticated under the wrong identity.

For a personal setup with a small, fixed set of Accounts, the Account is not
really a runtime choice — it is a property of which command you meant to run.
Encoding it in the command name makes the wrong-identity launch unrepresentable
rather than merely explicit.

## Decision

- Add `mkSlopAccount { claudeBin, jailShellBin, account }` to
  `lib/slop-env/slop-command.nix`, producing a `slop-<account>` command that
  bakes `NIX_SLOP_DEV_ACCOUNT` instead of reading it from `$1`. `--shell` stays
  a flag on the command and still routes to the network-confined `jail-shell`.
- Add two `programs.slop` options:
  - `perAccountCommands` (default `false`) — install one `slop-<account>` per
    entry in `accounts`.
  - `installBaseCommand` (default `true`) — install the positional `slop`.
  Setting both `false` is refused by assertion, as is `perAccountCommands` with
  an empty registry (it would install nothing silently).
- Defaults are chosen so an existing consumer's closure is unchanged: only
  `slop` is installed unless the new options are set.
- The security gate is unchanged. `mkSlopAccount` sets the same environment
  variable the positional command does, so the bins' own deny-by-default
  `accountResolveValidate` still refuses any Account outside the baked registry.
  This ADR changes ergonomics, not the trust boundary.

## Considered Options

- **Replace `mkSlop` outright.** Rejected: the positional form is the right
  shape for a large or changing registry, and for anyone scripting over
  Accounts. Both styles are cheap to keep and the options let a consumer pick.
- **Generate the commands downstream, in the consuming flake.** Rejected: the
  Account registry already lives in `programs.slop.accounts`; a downstream
  wrapper list would duplicate it, so adding an Account would mean editing two
  places and the two could silently drift.
- **Derive the command name from a template option** (e.g. `commandPrefix`).
  Rejected as unnecessary indirection — Accounts are already constrained to
  `[A-Za-z0-9._-]+`, so `slop-<account>` is always a valid command name, and a
  consumer who wants `slop-1`/`slop-2` simply names the Accounts `1` and `2`.

## Consequences

- A consumer can set `perAccountCommands = true; installBaseCommand = false;`
  to expose exactly one command per identity and nothing else. With Accounts
  named `1` and `2` that is `slop-1` and `slop-2`.
- `slop-<account> --shell` is the restricted escape hatch for that Account;
  there is no way to reach the jail-shell without naming an identity.
- Adding an Account now adds a command. That is the intent, but it means the
  set of installed binaries changes with the registry — worth knowing when
  reading a system closure diff.
- Because nixpkgs' name parser reads `slop-1` as pname `slop` + version `1`,
  anything introspecting these packages must use the raw derivation `name`;
  `lib.getName` collapses them all to `slop`. The module test documents this.
