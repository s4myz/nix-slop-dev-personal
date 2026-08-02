# Build the `sandboxed` wrapper from the consumer's nixpkgs

ADR-0002 has the Linux wrapper resolve the five privileged tools (`systemd-run`,
`systemctl`, `tail`, `auditctl`, `ausearch`) to **embedded Nix store paths** on
NixOS, on the premise that "the NixOS module keeps them in sync". The module
grants NOPASSWD sudo for exactly those five commands.

That premise silently required something never stated: that the wrapper and the
sudoers rules come from the *same* nixpkgs. They did not.

- `modules/sandboxed/default.nix` builds the sudoers rules from `pkgs` — the
  **consumer's** nixpkgs, since it is a NixOS module.
- `security.sandboxed.package` defaulted to
  `flake.packages.<system>.sandboxed`, and `lib.slopEnv` passed
  `self.packages.<system>.sandboxed` to every launcher — both built from **this
  flake's** nixpkgs.

A consumer pinning its own nixpkgs therefore got a wrapper invoking
`…-systemd-260.1/bin/systemd-run` while sudo permitted only
`…-systemd-260.2/bin/systemd-run`. Both sides were on `nixos-26.05`; the revs
had merely drifted. Every launch died at:

```
sudo: a terminal is required to read the password
sudo: a password is required
```

There is no diagnostic pointing at the cause. The sandbox appears simply broken,
and `--print-tools` (added by ADR-0002 for exactly this class of question) has to
be compared against `sudo -l` by hand to see it.

## Decision

- `security.sandboxed.package` defaults to
  `pkgs.callPackage ../../packages/sandboxed/default.nix { inherit stateDir; }`
  — the consumer's `pkgs`, the same one the sudoers rules interpolate.
- `lib.slopEnv` builds its Linux `sandboxed` the same way, from the `pkgs` the
  caller handed it, so every launcher agrees with the module.
- Darwin keeps `self.packages.<system>.sandboxed`: Seatbelt needs no sudo, so
  there is no sudoers rule to agree with, and the profiles override the Darwin
  wrapper per-jail anyway.
- `tests/sudoers-tool-path-agreement.nix` asserts the derivation identity
  `security.sandboxed.package == <the system's pkgs>.callPackage ./packages/sandboxed`,
  under an overlay that deliberately moves `systemd` and `audit` to different
  store paths. Without that overlay both wirings agree trivially — which is
  precisely why the bug shipped and why the first two attempts at this test
  passed against the broken code.

## Considered Options

- **Resolve the tools by bare name on NixOS too** (drop the embedded paths).
  Rejected: ADR-0002 chose embedded paths on NixOS deliberately, and a bare-name
  sudoers rule is a much weaker grant — `sudo systemd-run` would match whatever
  `secure_path` resolves to.
- **Have the module assert the paths agree and fail the build.** Rejected as
  strictly worse than making them agree by construction; it turns a silent
  breakage into a loud one but still leaves the consumer with no working sandbox.
- **`follows`-pin the consumer's nixpkgs to this flake's.** Rejected: it is not
  this flake's place to dictate a consumer's nixpkgs, and it would only move the
  failure to consumers who decline.

## Consequences

- The wrapper is now built per-consumer rather than shared, so a consumer on a
  different nixpkgs builds its own `sandboxed` derivation. It is a small shell
  script; the cost is negligible.
- `packages.<system>.sandboxed` remains for direct `nix build`/`nix run` use and
  is unchanged. Only what the *module* and *lib* hand out changed.
- Consumers on a nixpkgs matching this flake's see byte-identical output.
