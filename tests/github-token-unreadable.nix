# A configured githubTokenFile that is unreadable at launch must fail-closed
# (ADR-0019): no silent launch without the token. The launcher reads the path
# at invocation and refuses (non-zero, clear error) before exec — mirroring the
# apikey-keyFile fail-closed (account-apikey-unreadable.nix).
#
# Same shellHook-sourcing harness as account-launcher.nix; the baked
# githubTokenFile path points at a file that does not exist, so the token
# resolve takes its error branch.
{
  self,
  pkgs,
}:
let
  slop = self.lib.slopEnv pkgs;
  shellHook =
    (slop.mkBins {
      projectName = "ght-bad";
      githubTokenFile = "/nonexistent/slop-gh-token-does-not-exist";
    }).shellHook;
in
pkgs.runCommand "github-token-unreadable"
  {
    inherit shellHook;
    passAsFile = [ "shellHook" ];
  }
  ''
    set -u
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"

    mkdir -p "$TMPDIR/stub-bin"
    printf '#!/bin/sh\necho REACHED_EXEC\n' > "$TMPDIR/stub-bin/sandboxed"
    printf '#!/bin/sh\nexit 0\n' > "$TMPDIR/stub-bin/setpriv"
    printf '#!/bin/sh\nexit 0\n' > "$TMPDIR/stub-bin/jailed-claude"
    chmod +x "$TMPDIR/stub-bin/"*
    export PATH="$TMPDIR/stub-bin:$PATH"

    . "$shellHookPath" >/dev/null 2>&1 || true

    set +e
    claude_out="$(claude 2>err.txt)"
    rc=$?
    set -e

    if [ "$rc" -eq 0 ]; then
      echo "FAIL: unreadable githubTokenFile did not refuse launch" >&2
      cat err.txt >&2; exit 1
    fi
    if printf '%s' "$claude_out" | grep -q 'REACHED_EXEC'; then
      echo "FAIL: reached the jail exec despite an unreadable githubTokenFile" >&2; exit 1
    fi
    if ! grep -qi 'githubtokenfile' err.txt; then
      echo "FAIL: error did not mention the githubTokenFile" >&2; cat err.txt >&2; exit 1
    fi

    echo "ok: unreadable githubTokenFile fails closed before exec" > $out
  ''
