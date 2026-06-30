# Contract check for the `openEgress` mkBins/mkShell option (ADR-0016).
#
# Builds the claude launcher with openEgress on and off and asserts:
#   - openEgress=true  -> claude passes `--open-egress`, not the Anthropic allows
#   - openEgress=false -> claude keeps the three --allow flags, no --open-egress
#   - the restricted jail-shell never receives --open-egress (escape hatch)
{
  self,
  pkgs,
}:
let
  slop = self.lib.slopEnv pkgs;
  openBins = slop.mkBins {
    projectName = "oe-open";
    openEgress = true;
  };
  defaultBins = slop.mkBins {
    projectName = "oe-default";
  };
in
pkgs.runCommand "open-egress-launcher" { } ''
  openClaude="${openBins.agent}/bin/claude"
  defClaude="${defaultBins.agent}/bin/claude"
  openShell="${openBins.jail-shell}/bin/jail-shell"

  # openEgress=true: claude passes --open-egress and drops the Anthropic allows.
  if ! grep -q -- '--open-egress' "$openClaude"; then
    echo "FAIL: openEgress claude launcher is missing --open-egress" >&2
    exit 1
  fi
  if grep -q -- '--allow api.anthropic.com' "$openClaude"; then
    echo "FAIL: openEgress claude launcher still carries --allow api.anthropic.com" >&2
    exit 1
  fi

  # Default: claude keeps the allowlist, no --open-egress (byte-compatible).
  if ! grep -q -- '--allow api.anthropic.com' "$defClaude"; then
    echo "FAIL: default claude launcher lost its --allow flags" >&2
    exit 1
  fi
  if grep -q -- '--open-egress' "$defClaude"; then
    echo "FAIL: default claude launcher unexpectedly has --open-egress" >&2
    exit 1
  fi

  # jail-shell stays the restricted escape hatch: never opened by openEgress.
  if grep -q -- '--open-egress' "$openShell"; then
    echo "FAIL: jail-shell received --open-egress (must stay restricted)" >&2
    exit 1
  fi

  echo "ok: openEgress flips claude egress; jail-shell stays restricted; default unchanged" > $out
''
