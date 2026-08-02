# Eval-level tests for the ADR-0021 per-Account command options on
# `programs.slop`.
#
# Asserts which commands reach environment.systemPackages under each
# combination of `perAccountCommands` / `installBaseCommand`, and that the
# default (both unset) is byte-compatible with the pre-ADR-0021 module — only
# the positional `slop`. Pure eval, matching tests/nixos-module.nix.
{
  nixpkgs,
  pkgs,
  system,
  sandboxedModule,
  slopModule,
}:
let
  inherit (nixpkgs) lib;

  evalSlop =
    slopCfg:
    (lib.nixosSystem {
      inherit system;
      modules = [
        sandboxedModule
        slopModule
        {
          security.sandboxed = {
            enable = true;
            users = [ "agent-user" ];
          };
          programs.slop = {
            enable = true;
            accounts = {
              "1".type = "oauth";
              "2".type = "oauth";
            };
            defaultAccount = null;
          }
          // slopCfg;
        }
      ];
    }).config;

  # The command names a config installs, as a sorted list. Uses the raw
  # derivation `name`, NOT lib.getName: nixpkgs' name/version parser splits
  # "slop-1" into pname "slop" + version "1", which would collapse every
  # per-Account command to the same string.
  namesOf =
    cfg:
    lib.sort (a: b: a < b) (
      lib.concatMap (pkg: lib.optional (lib.hasPrefix "slop" pkg.name) pkg.name) (
        cfg.environment.systemPackages
      )
    );

  defaultNames = namesOf (evalSlop { });
  perAccountNames = namesOf (evalSlop {
    perAccountCommands = true;
    installBaseCommand = false;
  });
  bothNames = namesOf (evalSlop {
    perAccountCommands = true;
  });

  # Assertions the module declares are only *collected* at eval; they fire when
  # the system is built. Reach into them directly so this stays pure eval.
  failedAssertions = cfg: map (a: a.message) (lib.filter (a: !a.assertion) cfg.assertions);

  neitherFailures = failedAssertions (evalSlop {
    perAccountCommands = false;
    installBaseCommand = false;
  });
  noAccountsFailures =
    failedAssertions
      (lib.nixosSystem {
        inherit system;
        modules = [
          sandboxedModule
          slopModule
          {
            security.sandboxed = {
              enable = true;
              users = [ "agent-user" ];
            };
            programs.slop = {
              enable = true;
              perAccountCommands = true;
            };
          }
        ];
      }).config;

  expect =
    label: actual: wanted:
    lib.optional (actual != wanted)
      "${label}: expected [${lib.concatStringsSep " " wanted}] but got [${lib.concatStringsSep " " actual}]";

  failures =
    expect "default (both options unset)" defaultNames [ "slop" ]
    ++ expect "perAccountCommands + installBaseCommand=false" perAccountNames [
      "slop-1"
      "slop-2"
    ]
    ++ expect "perAccountCommands with the base command kept" bothNames [
      "slop"
      "slop-1"
      "slop-2"
    ]
    ++ lib.optional (
      neitherFailures == [ ]
    ) "installing neither command must fail an assertion, but none fired"
    ++ lib.optional (
      noAccountsFailures == [ ]
    ) "perAccountCommands with no declared accounts must fail an assertion, but none fired";
in
if failures == [ ] then
  pkgs.runCommand "per-account-slop-module" { } "touch $out"
else
  throw (lib.concatStringsSep "\n" failures)
