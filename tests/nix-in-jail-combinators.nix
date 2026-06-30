# Contract check for the `nixInJail` mkBins/mkShell option (ADR-0017).
#
# Builds the jailed launcher with nixInJail on and off and asserts the bwrap
# argv binds the whole /nix/store (ro) + the nix daemon socket, sets
# NIX_REMOTE=daemon, and deep-binds /etc/nix when on — and contains none of
# these when off (byte-compatible default).
#
# The end-to-end proof that `nix shell nixpkgs#X` actually resolves inside the
# jail lives in the functional nixosTest (tests/slop-personal-functional.nix);
# this is the cheap static guard that the combinators are emitted at all.
{
  self,
  pkgs,
}:
let
  slop = self.lib.slopEnv pkgs;
  onLauncher = "${(slop.mkBins {
    projectName = "nj-on";
    nixInJail = true;
  }).jailedShell}/bin/jailed-shell";
  offLauncher = "${(slop.mkBins {
    projectName = "nj-off";
  }).jailedShell}/bin/jailed-shell";
in
pkgs.runCommand "nix-in-jail-combinators" { } ''
  on="${onLauncher}"
  off="${offLauncher}"

  for needle in \
    '--ro-bind /nix/store /nix/store' \
    '/nix/var/nix/daemon-socket/socket' \
    '--setenv NIX_REMOTE daemon' \
    'bindRuntime 5 /etc/nix'
  do
    if ! grep -qF -- "$needle" "$on"; then
      echo "FAIL: nixInJail=true launcher missing: $needle" >&2
      exit 1
    fi
    if grep -qF -- "$needle" "$off"; then
      echo "FAIL: nixInJail=false launcher unexpectedly contains: $needle" >&2
      exit 1
    fi
  done

  echo "ok: nixInJail binds /nix/store + daemon socket + NIX_REMOTE + /etc/nix; default clean" > $out
''
