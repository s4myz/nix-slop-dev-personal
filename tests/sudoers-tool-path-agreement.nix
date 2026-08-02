# Regression guard: the sandboxed wrapper must be built from the SAME pkgs the
# module's sudoers rules are built from.
#
# ADR-0002 has the wrapper hardcode Nix store paths for systemd-run, systemctl,
# tail, auditctl and ausearch on NixOS, and the module grants NOPASSWD sudo for
# those same five. The two only agree if they come from one nixpkgs.
#
# They did not. `security.sandboxed.package` and `lib.slopEnv`'s `sandboxed`
# both came from `flake.packages.<system>.sandboxed` — this flake's OWN nixpkgs
# — while the sudoers rules are built from the consumer's `pkgs`. A consumer
# whose nixpkgs had drifted (both on nixos-26.05, different revs) got a wrapper
# calling systemd-260.1/bin/systemd-run while sudo permitted only
# systemd-260.2/bin/systemd-run, so EVERY launch died on a password prompt with
# no diagnostic beyond "sudo: a password is required".
#
# The check is the derivation identity `security.sandboxed.package` ==
# `<the system's own pkgs>.callPackage ./packages/sandboxed { inherit stateDir; }`.
# That is equivalent to comparing the embedded paths but costs nothing: it is
# pure eval, so no systemd (drifted or otherwise) is ever built.
#
# The drift overlay is what gives the test teeth — evaluated against this flake's
# own nixpkgs both wirings agree trivially, which is exactly why the bug shipped.
# overrideAttrs rather than a fresh derivation because nixpkgs' own
# systemdMinimal does `systemd.override { ... }`, so it must stay overridable.
{
  nixpkgs,
  pkgs,
  system,
  sandboxedModule,
}:
let
  inherit (nixpkgs) lib;

  driftOverlay = _final: prev: {
    systemd = prev.systemd.overrideAttrs (old: {
      pname = "${old.pname or "systemd"}-drifted";
    });
    audit = prev.audit.overrideAttrs (old: {
      pname = "${old.pname or "audit"}-drifted";
    });
  };

  evaluatedSystem = lib.nixosSystem {
    inherit system;
    modules = [
      sandboxedModule
      {
        nixpkgs.overlays = [ driftOverlay ];
        security.sandboxed = {
          enable = true;
          users = [ "agent-user" ];
        };
        system.stateVersion = "26.05";
      }
    ];
  };
  evaluated = evaluatedSystem.config;

  # The pkgs the module itself saw — the same one its sudoers rules interpolate.
  systemPkgs = evaluatedSystem.pkgs;

  installed = evaluated.security.sandboxed.package;
  expected = systemPkgs.callPackage ../packages/sandboxed/default.nix {
    inherit (evaluated.security.sandboxed) stateDir;
  };

  # Sanity: the overlay must actually have moved systemd, or the test is inert.
  drifted = lib.hasInfix "systemd-drifted" systemPkgs.systemd.drvPath;
in
if !drifted then
  throw ''
    sudoers-tool-path-agreement is not exercising anything: the drift overlay
    did not move systemd's store path (${systemPkgs.systemd.drvPath}).
  ''
else if installed.drvPath != expected.drvPath then
  throw ''
    security.sandboxed.package is NOT built from the consumer's pkgs.

      installed: ${installed.drvPath}
      expected:  ${expected.drvPath}

    The wrapper embeds privileged-tool store paths (ADR-0002) while the sudoers
    rules grant paths from the consumer's pkgs. Built from two different
    nixpkgs, they disagree and every launch dies on a sudo password prompt.
    Build the wrapper with the consumer's `pkgs.callPackage`, not
    `flake.packages.<system>.sandboxed`.
  ''
else
  pkgs.runCommand "sudoers-tool-path-agreement" { } ''
    echo "ok: sandboxed wrapper and sudoers rules share one pkgs" > $out
  ''
