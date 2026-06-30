# Open egress as an opt-in posture; the Jail is the sole barrier

The Sandbox was built deny-by-default — `IPAddressDeny=any` plus a curated
per-invocation `--allow` list (`packages/sandboxed/default.nix`). For a personal
subscription-credential workflow the allowlist is constant friction: every
package registry, mirror, docs site, or CDN the agent needs must be whitelisted
first. The threat it defends — data exfiltration — is also decided by the
**filesystem Jail**, which already bounds what the agent can read. This fork
accepts trading the network barrier for ergonomics, with the Jail as the sole
barrier.

## Decision

- Add an opt-in `--open-egress` flag to the `sandboxed` wrapper and an
  `openEgress` arg to `mkBins`/`mkShell` (default `false`). When true, the four
  claude launcher sites pass `--open-egress`, and the wrapper omits
  `IPAddressDeny=any` and all `--allow`/resolv.conf/whitelist IP-property
  resolution, leaving the systemd unit with unrestricted egress.
- The auditd `connect` rule and the violation watcher stay wired, so every
  outbound connect is still recorded (`sandboxed --log`) even though none are
  blocked.
- The accepted threat model: the reachable-and-exfiltratable surface is the
  project CWD, the active Account's OAuth token, and the bound caches
  (`~/.cache`, `~/.npm`, `~/.local/share/claude-code`) — **not** `~/.ssh`, cloud
  or git credentials, or any other Account's token, none of which the Jail
  binds.
- The restricted `jail-shell` never receives `openEgress`; it stays
  network-confined as the escape hatch for secret work.

## Considered Options

- **Per-Account egress** (open for personal, deny-by-default for work).
  Rejected: egress is a Sandbox/network property and Accounts are an
  auth/identity property (ADR-0014); coupling them complicates the already-dense
  launcher and re-introduces the asymmetry this fork accepts globally.
- **Keep deny-by-default, grow a persistent allowlist** (`sandboxed --wl-add`).
  Rejected for this fork: a subscription dev loop touches an unbounded host set;
  curating it is endless and a stale allowlist silently breaks tools.
- **Open egress unconditionally** (drop the option). Rejected: the
  deny-by-default path is the Sandbox's reason to exist and is covered by
  `tests/sandbox-functional.nix`; keep it the default and the option opt-in so
  copiers can choose.

## Consequences

- When `openEgress = true`, the network is no longer a barrier; the Jail's
  filesystem confinement is load-bearing for secret safety. A posture-neutral
  always-in-context `secret-handling.md` rule and an open-egress-framed personal
  `CLAUDE.md` ship alongside this decision.
- auditd still logs every connect under the per-session key, so post-hoc review
  of where the agent reached is preserved.
- The default stays deny-by-default and byte-identical; only configs that opt in
  (the `slop` module/example) change behaviour. The template devShell drv
  baselines shift only because the `sandboxed` store path changed, and are
  re-blessed deliberately.
- Acceptable for this fork specifically because subscription (OAuth)
  credentials rotate often and in-tree secrets are never GitHub-shipped; the
  restricted `jail-shell` remains for genuine secret work.
