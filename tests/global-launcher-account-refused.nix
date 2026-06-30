# ADR-0018 preserves ADR-0014's deny-by-default Account resolution on the new
# global (placeholder) launcher path. With defaultAccount = null:
#   1. an unknown NIX_SLOP_DEV_ACCOUNT refuses non-zero before reaching the jail;
#   2. an unset NIX_SLOP_DEV_ACCOUNT (no default) refuses with "no Account
#      selected", before any state dir is touched.
{
  self,
  pkgs,
}:
let
  slop = self.lib.slopEnv pkgs;
  shellHook =
    (slop.mkBins {
      accounts = {
        personal = {
          type = "oauth";
        };
        work = {
          type = "oauth";
        };
      };
      defaultAccount = null;
    }).shellHook;
in
pkgs.runCommand "global-launcher-account-refused"
  {
    shellHook = shellHook;
    passAsFile = [ "shellHook" ];
  }
  ''
    set -u
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"

    mkdir -p "$TMPDIR/stub-bin"
    for cmd in sandboxed setpriv jailed-claude jailed-shell; do
      printf '#!/bin/sh\necho "REACHED_EXEC:$0"\n' > "$TMPDIR/stub-bin/$cmd"
      chmod +x "$TMPDIR/stub-bin/$cmd"
    done
    export PATH="$TMPDIR/stub-bin:$PATH"

    . "$shellHookPath" >/dev/null 2>&1 || true

    # 1. Unknown account refuses before exec.
    set +e
    unknown="$(NIX_SLOP_DEV_PROJECT_NAME=p NIX_SLOP_DEV_ACCOUNT=ghost claude 2>e1.txt)"; rc=$?
    set -e
    [ "$rc" -ne 0 ] || { echo "FAIL: unknown account did not refuse" >&2; exit 1; }
    if printf '%s' "$unknown" | grep -q REACHED_EXEC; then
      echo "FAIL: unknown account reached the jail exec" >&2; exit 1; fi
    grep -qi 'account' e1.txt || { echo "FAIL: refusal did not mention the account" >&2; cat e1.txt >&2; exit 1; }

    # 2. No selection + no default refuses with "no Account selected".
    set +e
    none="$(NIX_SLOP_DEV_PROJECT_NAME=p claude 2>e2.txt)"; rc=$?
    set -e
    [ "$rc" -ne 0 ] || { echo "FAIL: missing account selection did not refuse" >&2; exit 1; }
    if printf '%s' "$none" | grep -q REACHED_EXEC; then
      echo "FAIL: missing selection reached the jail exec" >&2; exit 1; fi
    grep -qi 'no Account selected' e2.txt || { echo "FAIL: missing selection error wrong" >&2; cat e2.txt >&2; exit 1; }

    echo "ok: deny-by-default account resolution preserved on the global launcher" > $out
  ''
