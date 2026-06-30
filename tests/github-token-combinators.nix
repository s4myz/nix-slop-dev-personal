# Contract check for the `githubTokenFile` mkBins/mkShell option (ADR-0019).
#
# Builds the jailed launcher with a token configured and without, asserting the
# bwrap argv forwards GH_TOKEN / GITHUB_TOKEN and sets the github.com git
# credential helper (`!gh auth git-credential`) when on — and contains none of
# these when off (byte-compatible default).
#
# The end-to-end proof that the launcher reads the file and `git push`
# authenticates lives in the functional path; this is the cheap static guard
# that the combinators are emitted at all. The fail-closed (unreadable token)
# behaviour is tested in github-token-unreadable.nix.
{
  self,
  pkgs,
}:
let
  slop = self.lib.slopEnv pkgs;
  onLauncher = "${(slop.mkBins {
    projectName = "ght-on";
    githubTokenFile = builtins.toFile "fake-gh-token" "ghp_faketoken";
  }).jailedAgent}/bin/jailed-claude";
  offLauncher = "${(slop.mkBins {
    projectName = "ght-off";
  }).jailedAgent}/bin/jailed-claude";
in
pkgs.runCommand "github-token-combinators" { } ''
  on="${onLauncher}"
  off="${offLauncher}"

  for needle in \
    'setenv GH_TOKEN' \
    'setenv GITHUB_TOKEN' \
    'GIT_CONFIG_KEY_0 credential.https://github.com.helper' \
    '!gh auth git-credential'
  do
    if ! grep -qF -- "$needle" "$on"; then
      echo "FAIL: githubTokenFile launcher missing: $needle" >&2
      exit 1
    fi
    if grep -qF -- "$needle" "$off"; then
      echo "FAIL: no-token launcher unexpectedly contains: $needle" >&2
      exit 1
    fi
  done

  echo "ok: githubTokenFile forwards GH_TOKEN/GITHUB_TOKEN + gh credential helper; default clean" > $out
''
