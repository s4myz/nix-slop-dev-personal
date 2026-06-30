# Live nix in the Jail: bind /nix/store (ro) + the daemon socket

The Jail binds only the closure of `basePkgs ++ projectPkgs` (`add-pkg-deps`),
so `nix` is on PATH but `nix shell nixpkgs#python3` fails inside the jail —
there is no whole `/nix/store` and no daemon socket. For a NixOS user the
natural way to get a missing tool is `nix shell`, and the curated-closure
property blocks it. This fork wants the agent to be self-sufficient for missing
dependencies.

## Decision

- Add an opt-in `nixInJail` arg to `mkBins`/`mkShell` (default `false`,
  NixOS-only). When true, `mkJailCombinators` appends: an `ro-bind` of
  `/nix/store`; a `try-rw-bind` of `/nix/var/nix/daemon-socket/socket`;
  `set-env NIX_REMOTE=daemon`; a deep bind of `/etc/nix` (so the
  experimental-features config and the system flake registry that resolves
  `nixpkgs#` resolve through the `/etc/static` → store symlink chain); and a
  tolerant `~/.local/state/nix` bind.
- The in-jail `nix` then talks to the host daemon, so `nix shell nixpkgs#<pkg>`
  resolves, substitutes, and runs on demand.
- This deliberately relaxes the Jail's "agent sees only its declared closure"
  property: the whole (world-readable) store becomes visible read-only.

## Considered Options

- **Toolchain-only** (pre-bake a generous `defaultBasePkgs`). Rejected: it
  bloats every closure, still cannot satisfy an unanticipated `nix shell
  nixpkgs#X`, and isn't what a NixOS user reaches for.
- **Confined / FOD-only nix** (bind the store ro but not the daemon socket,
  forcing offline/builtins-only). Rejected: without the daemon socket
  `nix shell nixpkgs#X` cannot build or substitute the missing closure, so the
  headline use case still fails — the half-measure has the cost without the
  benefit.
- **Full store + daemon as the default.** Rejected: it silently widens the read
  surface and build reachability of every existing config; opt-in keeps the
  curated-closure default honest and the byte-equality baselines green.

## Consequences

- The agent is an **untrusted nix client**: this host's `trusted-users` excludes
  the jailed user, so it can realise signature-valid derivations through the
  daemon but cannot reconfigure the daemon, add a substituter, or disable
  signature checks. The store bind is read-only. (Note: on a host where the
  launching user is in `trusted-users`, e.g. `@wheel`, the in-jail client is
  itself trusted — it can override client-side settings; it still cannot change
  system configuration, which needs root.)
- Given open egress (ADR-0016) the daemon socket adds **no new exfiltration
  vector** — an agent that can already reach the network can already fetch
  tools; what this adds is convenience and a larger read surface of the *store*
  (not the host filesystem, still Jail-confined).
- NixOS-only; on other platforms the option is out of scope for this fork.
  Default `false` keeps the combinator list byte-identical, so the no-option
  baselines are unaffected.
- Verified end-to-end on a NixOS host: inside the bwrap jail,
  `nix shell nixpkgs#cowsay -c cowsay …` resolves via the registry, realises
  through the daemon, fetches from cache.nixos.org, and runs.
