# Contract check for the `shareIdentityFile` mkBins/mkShell option (ADR-0020).
#
# With an Account active, builds the jailed launcher with identity sharing on
# and off. When on, .claude.json (the login identity) must be bound from the
# per-Account cross-project source (accounts/<acct>/.claude.json), mirroring the
# credentials graft; when off it stays a per-project rw entry and is never bound
# from the accounts dir (byte-compatible default).
#
# The end-to-end proof that one OAuth login carries across projects lives in the
# functional path; this is the cheap static guard that the graft is emitted.
{
  self,
  pkgs,
}:
let
  slop = self.lib.slopEnv pkgs;
  mk =
    share:
    "${(slop.mkBins {
      projectName = "ident-${if share then "on" else "off"}";
      accounts.acme.type = "oauth";
      defaultAccount = "acme";
      shareIdentityFile = share;
    }).jailedAgent}/bin/jailed-claude";
  onLauncher = mk true;
  offLauncher = mk false;
  # The per-Account identity graft: source -> per-project dest .claude.json.
  identityBind = "--bind ~/.local/state/claude/accounts/__SLOP_ENV_ACCOUNT__/.claude.json";
in
pkgs.runCommand "identity-sharing-combinators" { } ''
  on="${onLauncher}"
  off="${offLauncher}"

  if ! grep -qF -- '${identityBind}' "$on"; then
    echo "FAIL: shareIdentityFile=true launcher does not bind .claude.json from the per-Account source" >&2
    exit 1
  fi
  if grep -qF -- '${identityBind}' "$off"; then
    echo "FAIL: shareIdentityFile=false launcher unexpectedly binds .claude.json from the accounts dir" >&2
    exit 1
  fi

  # When off, .claude.json is a per-project rw (bind-try) entry instead.
  if ! grep -qF -- "__SLOP_ENV_ACCOUNT__/.claude.json" "$off"; then
    echo "FAIL: shareIdentityFile=false launcher lost its per-project .claude.json entry" >&2
    exit 1
  fi

  echo "ok: shareIdentityFile binds .claude.json from per-Account source; default keeps it per-project" > $out
''
