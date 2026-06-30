# A configured githubTokenFile that is unreadable at launch must be a
# BEST-EFFORT skip, NOT fail-closed (ADR-0019): pushing to private repos is an
# optional add-on, so a missing/unreadable token must NOT block the agent. The
# launcher prints a one-line stderr note and launches exactly as a no-token
# build would (no GH_TOKEN forward). Contrast the apikey-keyFile path, which is
# fail-closed (account-apikey-unreadable.nix) because the key is mandatory.
#
# Same shellHook-sourcing harness as account-launcher.nix; the baked
# githubTokenFile path points at a file that does not exist, so the token
# resolve takes its non-fatal else branch.
{
  self,
  pkgs,
}:
let
  slop = self.lib.slopEnv pkgs;
  shellHook =
    (slop.mkBins {
      projectName = "ght-missing";
      githubTokenFile = "/nonexistent/slop-gh-token-does-not-exist";
    }).shellHook;
in
pkgs.runCommand "github-token-missing-soft"
  {
    inherit shellHook;
    passAsFile = [ "shellHook" ];
  }
  ''
    set -u
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"

    mkdir -p "$TMPDIR/stub-bin"
    # Stub records that it ran, its args, and whether GH_TOKEN reached it.
    printf '#!/bin/sh\necho REACHED_EXEC\necho "ARGS:$*"\necho "GHTOK:''${GH_TOKEN-unset}"\n' > "$TMPDIR/stub-bin/sandboxed"
    printf '#!/bin/sh\nexit 0\n' > "$TMPDIR/stub-bin/setpriv"
    printf '#!/bin/sh\nexit 0\n' > "$TMPDIR/stub-bin/jailed-claude"
    chmod +x "$TMPDIR/stub-bin/"*
    export PATH="$TMPDIR/stub-bin:$PATH"

    . "$shellHookPath" >/dev/null 2>&1 || true

    set +e
    claude_out="$(claude 2>err.txt)"
    rc=$?
    set -e

    # Best-effort: the launch must PROCEED (the agent still works without push).
    if [ "$rc" -ne 0 ]; then
      echo "FAIL: unreadable githubTokenFile blocked the launch (should be best-effort)" >&2
      cat err.txt >&2; exit 1
    fi
    if ! printf '%s' "$claude_out" | grep -q 'REACHED_EXEC'; then
      echo "FAIL: launch did not reach exec despite best-effort token handling" >&2
      cat err.txt >&2; exit 1
    fi
    # No token must be forwarded when the file is absent.
    if printf '%s' "$claude_out" | grep -q -- '-e GH_TOKEN'; then
      echo "FAIL: GH_TOKEN forwarded despite an unreadable token file" >&2; exit 1
    fi
    if ! printf '%s' "$claude_out" | grep -q 'GHTOK:unset'; then
      echo "FAIL: GH_TOKEN leaked into the jail env despite an unreadable token file" >&2; exit 1
    fi
    # A note must be printed so the skip is discoverable, not silent.
    if ! grep -qi 'githubtokenfile' err.txt; then
      echo "FAIL: no stderr note about the unreadable githubTokenFile" >&2; cat err.txt >&2; exit 1
    fi

    echo "ok: unreadable githubTokenFile is a best-effort skip (launches, no GH forward, with a note)" > $out
  ''
