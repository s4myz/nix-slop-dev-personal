# The personal posture's always-in-context guidance must carry both the
# open-egress framing (from the personal CLAUDE.md) and the posture-neutral
# secret-handling rule (from the default rulesDir). mkContext concatenates the
# agentMdFile + every rules/*.md (shared.nix), so we assert on that string
# directly — no build needed.
{
  self,
  pkgs,
}:
let
  slop = self.lib.slopEnv pkgs;
  ctx = slop.profiles.claude.mkContext {
    agentMdFile = slop.personalDefaults.agentMdFile;
    rulesDir = ../lib/slop-env/defaults/rules;
  };
  hasOpenEgress = pkgs.lib.hasInfix "Network egress is open" ctx;
  hasSecretRule = pkgs.lib.hasInfix "# Secret handling" ctx;
  hasJailShellEscape = pkgs.lib.hasInfix "restricted **jail-shell**" ctx;
in
if hasOpenEgress && hasSecretRule && hasJailShellEscape then
  pkgs.runCommand "secret-handling-in-context" { } ''
    echo "ok: open-egress posture + secret-handling rule both in context" > $out
  ''
else
  throw ''
    personal context missing required guidance:
      open-egress framing: ${pkgs.lib.boolToString hasOpenEgress}
      secret-handling rule: ${pkgs.lib.boolToString hasSecretRule}
      jail-shell escape note: ${pkgs.lib.boolToString hasJailShellEscape}
  ''
