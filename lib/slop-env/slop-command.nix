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
}
