# Contract check for the `gitlabTokenFile` mkBins/mkShell option.
#
# Mirrors github-token-combinators.nix: builds the jailed launcher with a GitLab
# token configured and without, asserting the bwrap argv forwards GITLAB_TOKEN
# when on and contains none of it when off (byte-compatible default).
#
# Also pins the two things that make this wiring easy to get silently wrong:
#   - the `-e GITLAB_TOKEN` forward must actually reach the sandboxed call, or
#     the jail's `env -i` drops the exported var;
#   - GitLab is API-only, so it must NOT add a git credential helper — a second
#     helper without bumping GIT_CONFIG_COUNT is ignored by git anyway.
{
  self,
  pkgs,
}:
let
  slop = self.lib.slopEnv pkgs;
  onLauncher = "${(slop.mkBins {
    projectName = "glt-on";
    gitlabTokenFile = builtins.toFile "fake-gitlab-token" "glpat-faketoken";
  }).jailedAgent}/bin/jailed-claude";
  offLauncher = "${(slop.mkBins {
    projectName = "glt-off";
  }).jailedAgent}/bin/jailed-claude";
in
pkgs.runCommand "gitlab-token-combinators" { } ''
  on="${onLauncher}"
  off="${offLauncher}"

  if ! grep -qF -- 'setenv GITLAB_TOKEN' "$on"; then
    echo "FAIL: gitlabTokenFile launcher does not forward GITLAB_TOKEN" >&2
    exit 1
  fi
  if grep -qF -- 'setenv GITLAB_TOKEN' "$off"; then
    echo "FAIL: no-token launcher unexpectedly forwards GITLAB_TOKEN" >&2
    exit 1
  fi

  # API-only: a GitLab-only launcher wires no credential helper at all, so
  # GIT_CONFIG_* stays absent and the GitHub path's count of "1" is untouched.
  if grep -qF -- 'credential.' "$on"; then
    echo "FAIL: gitlabTokenFile launcher wired a git credential helper" >&2
    exit 1
  fi
  if grep -qF -- 'GIT_CONFIG_COUNT' "$on"; then
    echo "FAIL: GitLab-only launcher unexpectedly sets GIT_CONFIG_COUNT" >&2
    exit 1
  fi

  echo "ok: gitlabTokenFile forwards GITLAB_TOKEN; no credential helper; default clean" > $out
''
