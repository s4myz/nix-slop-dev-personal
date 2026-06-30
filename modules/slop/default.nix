flake:
{
  config,
  lib,
  pkgs,
  ...
}:

# ADR-0018 NixOS module: install a global `slop <account>` command system-wide.
#
# `slop` launches jailed Claude Code under a chosen Account from ANY directory,
# with per-directory project isolation derived from $PWD. This is the open-
# egress + live-nix personal posture (ADR-0016/0017): by default the agent
# reaches any host (the filesystem Jail is the only barrier) and can `nix shell
# nixpkgs#X` in-jail. `slop --shell <account>` gives the restricted,
# network-confined jail-shell escape hatch for secret work.
#
# Requires security.sandboxed.enable (NOPASSWD sudo + auditd prerequisites).
let
  cfg = config.programs.slop;
  slop = flake.lib.slopEnv pkgs;

  # Build the placeholder+accounts bins (no projectName -> per-$PWD isolation).
  # agentMdFile/rulesDir/skillsDir are only forwarded when set, so unset ones
  # fall back to the lib defaults (which carry the corrected open-egress posture
  # + the always-in-context secret-handling rule).
  bins = slop.mkBins (
    {
      inherit (cfg)
        accounts
        defaultAccount
        openEgress
        nixInJail
        shareIdentityFile
        ;
    }
    // lib.optionalAttrs (cfg.agentMdFile != null) { inherit (cfg) agentMdFile; }
    // lib.optionalAttrs (cfg.rulesDir != null) { inherit (cfg) rulesDir; }
    // lib.optionalAttrs (cfg.skillsDir != null) { inherit (cfg) skillsDir; }
    // lib.optionalAttrs (cfg.githubTokenFile != null) { inherit (cfg) githubTokenFile; }
  );

  slopCmd = slop.mkSlop {
    claudeBin = bins.agent;
    jailShellBin = bins.jail-shell;
    accountNames = builtins.attrNames cfg.accounts;
  };
in
{
  options.programs.slop = {
    enable = lib.mkEnableOption ''
      the global `slop <account>` jailed Claude launcher (open egress + live nix)'';

    accounts = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            type = lib.mkOption {
              type = lib.types.enum [
                "oauth"
                "apikey"
              ];
              default = "oauth";
              description = "Account auth type: subscription OAuth login or API key.";
            };
            keyFile = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = ''
                For apikey Accounts, a runtime-readable path to the API key
                (e.g. /run/agenix/...). The path is baked, never the secret.
              '';
            };
          };
        }
      );
      default = { };
      example = {
        personal.type = "oauth";
        work.type = "oauth";
      };
      description = "Closed Account registry baked into the slop command (ADR-0014/0018).";
    };

    defaultAccount = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Account used when NIX_SLOP_DEV_ACCOUNT is unset. null (the default)
        makes the account always explicit (`slop <account>`), so you can never
        fire the wrong identity at a repo.
      '';
    };

    openEgress = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Open network egress for the agent (ADR-0016). When true (the default
        for this module) the agent reaches ANY host and the filesystem Jail is
        the only barrier — keep secrets out of the project tree and caches (see
        the always-in-context secret-handling rule). The restricted
        `slop --shell <account>` is unaffected and stays network-confined.
      '';
    };

    nixInJail = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Bind /nix/store + the nix daemon socket into the jail so the agent can
        `nix shell nixpkgs#<pkg>` for missing tools (ADR-0017). NixOS-only.
      '';
    };

    shareIdentityFile = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Share the Claude login identity (.claude.json: oauthAccount, onboarding)
        across all projects per Account, so one OAuth login per Account carries
        everywhere instead of re-prompting in each new project directory
        (ADR-0020). The OAuth token (.credentials.json) is already per-Account
        cross-project; this extends the same to the identity file. Default true
        for this module (the personal "log in once" posture).
      '';
    };

    githubTokenFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Runtime-readable path to a GitHub token (e.g. /run/agenix/gh-token). When
        set, the launcher reads it and forwards GH_TOKEN / GITHUB_TOKEN into the
        jail plus a github.com git credential helper, so the agent can push to
        private repos in long-running, unattended sessions (ADR-0019). The path
        is baked, never the secret. With openEgress the token is reachable by
        anything in the jail — prefer a narrowly-scoped fine-grained PAT.
        Best-effort: a missing/unreadable file at launch is a non-fatal skip
        (launches without push auth, prints a stderr note), so it is safe to set
        this path before the secret exists — the next launch after a readable
        token appears there picks it up. null (the default) wires nothing.
      '';
    };

    agentMdFile = lib.mkOption {
      type = lib.types.path;
      default = slop.personalDefaults.agentMdFile;
      defaultText = lib.literalExpression "the open-egress + live-nix personal CLAUDE.md";
      description = ''
        The always-in-context CLAUDE.md. Defaults to the personal posture
        guidance (open egress + live nix); the posture-neutral secret-handling
        rule is added separately via the default rulesDir.
      '';
    };

    rulesDir = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Override the rules/ dir concatenated into context (null = lib default).";
    };

    skillsDir = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Skills bundle bound read-only into the jail (null = none).";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.security.sandboxed.enable;
        message = ''
          programs.slop requires security.sandboxed.enable = true (it provides
          the NOPASSWD sudo + auditd prerequisites the sandboxed wrapper needs).
        '';
      }
    ];
    environment.systemPackages = [ slopCmd ];
  };
}
