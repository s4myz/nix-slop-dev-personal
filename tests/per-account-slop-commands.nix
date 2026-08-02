# Contract check for `mkSlopAccount` and the per-Account command style (ADR-0021).
#
# Asserts the generated `slop-<account>` command bakes its Account in (so it can
# never be omitted or mistyped at the call site), still routes `--shell` to the
# network-confined jail-shell, and — unlike `mkSlop` — consumes no positional
# argument for the Account.
#
# The NixOS-module half (perAccountCommands / installBaseCommand selecting which
# commands land in environment.systemPackages) is covered by
# tests/per-account-slop-module.nix; this is the cheap builder-level guard.
{
  self,
  pkgs,
}:
let
  slop = self.lib.slopEnv pkgs;

  bins = slop.mkBins {
    accounts = {
      "1".type = "oauth";
      "2".type = "oauth";
    };
    defaultAccount = null;
  };

  mk =
    account:
    slop.mkSlopAccount {
      claudeBin = bins.agent;
      jailShellBin = bins.jail-shell;
      inherit account;
    };

  one = mk "1";
  two = mk "2";

  positional = slop.mkSlop {
    claudeBin = bins.agent;
    jailShellBin = bins.jail-shell;
    accountNames = [
      "1"
      "2"
    ];
  };
in
pkgs.runCommand "per-account-slop-commands" { } ''
  one="${one}/bin/slop-1"
  two="${two}/bin/slop-2"
  positional="${positional}/bin/slop"

  # The command is named for its Account, not the generic `slop`.
  for f in "$one" "$two"; do
    if [ ! -x "$f" ]; then
      echo "FAIL: expected executable $f" >&2
      exit 1
    fi
  done

  # Each bakes its own identity.
  if ! grep -qF -- 'export NIX_SLOP_DEV_ACCOUNT=1' "$one"; then
    echo "FAIL: slop-1 does not bake Account 1" >&2
    exit 1
  fi
  if ! grep -qF -- 'export NIX_SLOP_DEV_ACCOUNT=2' "$two"; then
    echo "FAIL: slop-2 does not bake Account 2" >&2
    exit 1
  fi
  if grep -qF -- 'NIX_SLOP_DEV_ACCOUNT=2' "$one"; then
    echo "FAIL: slop-1 leaks Account 2" >&2
    exit 1
  fi

  # The Account is NOT read from a positional argument (that is mkSlop's job),
  # so no argument-count usage gate should be present.
  if grep -qF -- 'account="$1"' "$one"; then
    echo "FAIL: slop-1 still reads the Account positionally" >&2
    exit 1
  fi
  if ! grep -qF -- 'account="$1"' "$positional"; then
    echo "FAIL: mkSlop no longer reads the Account positionally" >&2
    exit 1
  fi

  # --shell still reaches the restricted, network-confined jail-shell.
  for f in "$one" "$two"; do
    if ! grep -qF -- 'exec jail-shell "$@"' "$f"; then
      echo "FAIL: $f does not route --shell to jail-shell" >&2
      exit 1
    fi
    if ! grep -qF -- 'exec claude "$@"' "$f"; then
      echo "FAIL: $f does not exec claude by default" >&2
      exit 1
    fi
  done

  echo "ok: slop-1/slop-2 bake their Account, keep --shell, take no positional account" > $out
''
