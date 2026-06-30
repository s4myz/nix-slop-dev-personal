# ADR-0018 global launcher: per-directory project isolation. The placeholder
# account launcher derives projectName from $PWD (or NIX_SLOP_DEV_PROJECT_NAME),
# so `slop <acct>` in two different directories gets two distinct
# projects/<dir>/<acct> session roots under the same Account, with no cross-dir
# leakage. Also pins the $PWD sanitisation (spaces / metacharacters -> _).
{
  self,
  pkgs,
}:
let
  slop = self.lib.slopEnv pkgs;
  shellHook =
    (slop.mkBins {
      accounts = {
        acme = {
          type = "oauth";
        };
      };
      defaultAccount = null;
    }).shellHook;
in
pkgs.runCommand "global-launcher-cross-dir-isolation"
  {
    shellHook = shellHook;
    passAsFile = [ "shellHook" ];
  }
  ''
    set -eu
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"

    mkdir -p "$TMPDIR/stub-bin"
    printf '#!/bin/sh\necho "CFG=$CLAUDE_CONFIG_DIR"\n' > "$TMPDIR/stub-bin/sandboxed"
    printf '#!/bin/sh\nexit 0\n' > "$TMPDIR/stub-bin/setpriv"
    printf '#!/bin/sh\nexit 0\n' > "$TMPDIR/stub-bin/jailed-claude"
    chmod +x "$TMPDIR/stub-bin/"*
    export PATH="$TMPDIR/stub-bin:$PATH"

    . "$shellHookPath" >/dev/null 2>&1 || true

    # Two distinct directories, same account -> distinct project roots.
    a="$(NIX_SLOP_DEV_PROJECT_NAME=dirAlpha NIX_SLOP_DEV_ACCOUNT=acme claude 2>/dev/null)"
    b="$(NIX_SLOP_DEV_PROJECT_NAME=dirBeta  NIX_SLOP_DEV_ACCOUNT=acme claude 2>/dev/null)"

    echo "$a" | grep -q "CFG=$HOME/.local/state/claude/projects/dirAlpha/acme" || {
      echo "FAIL: dirAlpha config dir wrong" >&2; echo "$a" >&2; exit 1; }
    echo "$b" | grep -q "CFG=$HOME/.local/state/claude/projects/dirBeta/acme" || {
      echo "FAIL: dirBeta config dir wrong" >&2; echo "$b" >&2; exit 1; }
    if echo "$b" | grep -q "dirAlpha"; then
      echo "FAIL: dirBeta run leaked dirAlpha" >&2; exit 1; fi

    # $PWD sanitisation: a directory name with spaces/metacharacters is reduced
    # to the safe charset before it can reach the sed/path.
    mkdir -p "$TMPDIR/sp ace&proj"
    cd "$TMPDIR/sp ace&proj"
    c="$(NIX_SLOP_DEV_ACCOUNT=acme claude 2>/dev/null)"
    echo "$c" | grep -q "CFG=$HOME/.local/state/claude/projects/sp_ace_proj/acme" || {
      echo "FAIL: \$PWD with spaces/metacharacters not sanitised to sp_ace_proj" >&2; echo "$c" >&2; exit 1; }

    echo "ok: per-directory project isolation + \$PWD sanitisation on the global launcher" > $out
  ''
