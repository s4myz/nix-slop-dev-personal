{ pkgs }:

# ADR-0018 global launcher. `mkSlop` wraps the placeholder+accounts claude /
# jail-shell bins (from mkBins with a baked Account registry and no projectName)
# in a single `slop` command usable from ANY directory:
#
#   slop <account> [args...]          -> jailed claude under <account>
#   slop --shell <account> [args...]  -> restricted jail-shell under <account>
#                                        (network-confined escape hatch)
#
# The underlying bins derive projectName from $PWD, so `slop work` in two
# directories gets two isolated session roots. The account registry is baked
# into those bins (the security gate is the bin's own deny-by-default
# accountResolveValidate); the accountNames here drive the usage banner only.
let
  lib = pkgs.lib;
in
{
  mkSlop =
    {
      claudeBin,
      jailShellBin,
      accountNames,
    }:
    pkgs.writeShellApplication {
      name = "slop";
      runtimeInputs = [
        claudeBin
        jailShellBin
      ];
      text = ''
        mode=agent
        if [ "''${1:-}" = "--shell" ]; then
          mode=shell
          shift
        fi
        if [ "$#" -lt 1 ]; then
          printf 'usage: slop [--shell] <account> [args...]\n  accounts: %s\n' \
            ${lib.escapeShellArg (lib.concatStringsSep " " accountNames)} >&2
          exit 2
        fi
        account="$1"
        shift
        export NIX_SLOP_DEV_ACCOUNT="$account"
        if [ "$mode" = shell ]; then
          exec jail-shell "$@"
        fi
        exec claude "$@"
      '';
    };

  # ADR-0021 per-Account launcher. Same wrapper as `mkSlop`, but with the
  # Account baked in rather than read from $1, exposed as `slop-<account>`:
  #
  #   slop-1 [args...]            -> jailed claude under Account `1`
  #   slop-1 --shell [args...]    -> restricted jail-shell under Account `1`
  #
  # One command per identity means the Account can't be omitted or mistyped at
  # the call site — the wrong-identity-at-a-repo failure `defaultAccount = null`
  # guards against becomes unrepresentable. `--shell` moves to a flag on the
  # command (there is no positional Account left to precede).
  #
  # `account` still flows through the bins' own deny-by-default
  # accountResolveValidate, so a command built for an Account outside the baked
  # registry refuses to launch exactly as `slop <bad-account>` does.
  mkSlopAccount =
    {
      claudeBin,
      jailShellBin,
      account,
    }:
    pkgs.writeShellApplication {
      name = "slop-${account}";
      runtimeInputs = [
        claudeBin
        jailShellBin
      ];
      text = ''
        mode=agent
        if [ "''${1:-}" = "--shell" ]; then
          mode=shell
          shift
        fi
        export NIX_SLOP_DEV_ACCOUNT=${lib.escapeShellArg account}
        if [ "$mode" = shell ]; then
          exec jail-shell "$@"
        fi
        exec claude "$@"
      '';
    };
}
