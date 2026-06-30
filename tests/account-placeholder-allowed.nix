# ADR-0018 lifts ADR-0014's "Accounts require a concrete projectName" rule.
# The placeholder launcher now resolves BOTH the projectName (from $PWD) and the
# Account placeholders, so `accounts` + no `projectName` is a SUPPORTED path
# (the global `slop <account>` command). This test is the inverse of the old
# account-zerotouch-refused.nix:
#   1. eval: mkBins with `accounts` and no `projectName` now SUCCEEDS;
#   2. runtime: the emitted (placeholder) account launcher resolves the
#      projectName from NIX_SLOP_DEV_PROJECT_NAME and rewrites BOTH placeholders,
#      pointing CLAUDE_CONFIG_DIR at projects/<proj>/<acct> and the credential
#      graft at accounts/<acct>, with no placeholder left unsubstituted.
{
  self,
  pkgs,
}:
let
  slop = self.lib.slopEnv pkgs;
  accts = {
    acme = {
      type = "oauth";
    };
    globex = {
      type = "oauth";
    };
  };

  placeholder = builtins.tryEval (
    (slop.mkBins {
      accounts = accts;
      defaultAccount = null;
    }).shellHook
  );
  concrete = builtins.tryEval (
    (slop.mkBins {
      projectName = "acct-zt";
      accounts = accts;
      defaultAccount = "acme";
    }).shellHook
  );
in
if !placeholder.success then
  throw "regression: Accounts + placeholder projectName must now evaluate (ADR-0018)"
else if !concrete.success then
  throw "regression: Accounts with a concrete projectName must still evaluate"
else
  pkgs.runCommand "account-placeholder-allowed"
    {
      shellHook = placeholder.value;
      passAsFile = [ "shellHook" ];
    }
    ''
      set -eu
      export HOME="$TMPDIR/home"
      mkdir -p "$HOME"

      mkdir -p "$TMPDIR/stub-bin"
      cat > "$TMPDIR/stub-bin/sandboxed" <<'STUB'
      #!/bin/sh
      echo "CFG=$CLAUDE_CONFIG_DIR"
      for arg in "$@"; do
        if [ -f "$arg" ]; then echo "JAILED_BEGIN"; cat "$arg"; echo "JAILED_END"; fi
      done
      STUB
      printf '#!/bin/sh\nexit 0\n' > "$TMPDIR/stub-bin/setpriv"
      # Fake jailed launcher carrying BOTH placeholder contexts the real jail
      # bakes when accountsActive && usesPlaceholder.
      cat > "$TMPDIR/stub-bin/jailed-claude" <<'STUB'
      #!/bin/sh
      # SESSION:/h/.local/state/claude/projects/__SLOP_ENV_PROJECT_NAME__/__SLOP_ENV_ACCOUNT__/sessions
      # CRED:/h/.local/state/claude/accounts/__SLOP_ENV_ACCOUNT__/.credentials.json
      echo JAILED_RAN
      STUB
      chmod +x "$TMPDIR/stub-bin/"*
      export PATH="$TMPDIR/stub-bin:$PATH"

      . "$shellHookPath" >/dev/null 2>&1 || true

      res="$(NIX_SLOP_DEV_PROJECT_NAME=projA NIX_SLOP_DEV_ACCOUNT=acme claude 2>/dev/null)"

      echo "$res" | grep -q "CFG=$HOME/.local/state/claude/projects/projA/acme" || {
        echo "FAIL: CLAUDE_CONFIG_DIR not projects/<proj>/<acct>" >&2; echo "$res" >&2; exit 1; }
      echo "$res" | grep -q "/projects/projA/acme/sessions" || {
        echo "FAIL: projectName+account session path not rewritten" >&2; echo "$res" >&2; exit 1; }
      echo "$res" | grep -q "/accounts/acme/.credentials.json" || {
        echo "FAIL: credential path placeholder not rewritten" >&2; echo "$res" >&2; exit 1; }
      if echo "$res" | grep -qE "__SLOP_ENV_PROJECT_NAME__|__SLOP_ENV_ACCOUNT__"; then
        echo "FAIL: a placeholder was left unsubstituted in the dest paths" >&2; echo "$res" >&2; exit 1; fi
      [ -d "$HOME/.local/state/claude/accounts/acme" ] || {
        echo "FAIL: per-Account credential dir accounts/acme not created" >&2; exit 1; }

      echo "ok: accounts+placeholder evaluates; both placeholders resolve at runtime" > $out
    ''
