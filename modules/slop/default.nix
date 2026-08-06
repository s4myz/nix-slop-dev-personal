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
# ADR-0021 adds an alternative command style: `perAccountCommands` installs one
# `slop-<account>` per Account, and `installBaseCommand = false` drops the
# positional form, so every launch names its identity in the command itself.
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
        bypassPermissions
        ;
    }
    // lib.optionalAttrs (cfg.agentMdFile != null) { inherit (cfg) agentMdFile; }
    // lib.optionalAttrs (cfg.rulesDir != null) { inherit (cfg) rulesDir; }
    // lib.optionalAttrs (cfg.skillsDir != null) { inherit (cfg) skillsDir; }
    // lib.optionalAttrs (cfg.githubTokenFile != null) { inherit (cfg) githubTokenFile; }
    // lib.optionalAttrs (cfg.gitlabTokenFile != null) { inherit (cfg) gitlabTokenFile; }
  );

  slopCmd = slop.mkSlop {
    claudeBin = bins.agent;
    jailShellBin = bins.jail-shell;
    accountNames = builtins.attrNames cfg.accounts;
  };

  # ADR-0021: one `slop-<account>` command per declared Account. Built from the
  # same bins, so the two command styles are the same jail under the hood.
  perAccountCmds = lib.mapAttrsToList (
    account: _:
    slop.mkSlopAccount {
      claudeBin = bins.agent;
      jailShellBin = bins.jail-shell;
      inherit account;
    }
  ) cfg.accounts;

  codexBins = slop.mkBins {
    agent = slop.profiles.codex;
    inherit (cfg) openEgress nixInJail;
    skillsDir = cfg.skillsDir;
    githubTokenFile = cfg.githubTokenFile;
    gitlabTokenFile = cfg.gitlabTokenFile;
  };
  slop3 = pkgs.writeShellApplication {
    name = "slop-3";
    runtimeInputs = [ codexBins.agent codexBins.jail-shell ];
    text = ''
      if [ "''${1:-}" = "--shell" ]; then
        shift
        exec jail-shell "$@"
      fi
      exec codex "$@"
    '';
  };
in
{
  options.programs.slop = {
    enable = lib.mkEnableOption "the global `slop <account>` jailed Claude launcher (open egress + live nix)";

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

    perAccountCommands = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Also install one `slop-<account>` command per declared Account
        (ADR-0021), e.g. accounts named `1` and `2` yield `slop-1` and `slop-2`.
        Each bakes its identity in, so the Account cannot be omitted or
        mistyped at the call site; `slop-<account> --shell` is the restricted
        jail-shell for that Account. false (the default) installs only the
        positional `slop <account>` command, byte-for-byte as before.
      '';
    };

    installBaseCommand = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Install the positional `slop <account>` command. Set false alongside
        perAccountCommands to expose ONLY the per-Account commands, so every
        launch names its identity in the command itself. Setting both this and
        perAccountCommands false installs nothing and is refused.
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

    bypassPermissions = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Always launch the agent in bypass-permissions mode with the danger
        disclaimer pre-accepted, so no permission prompts and no warning
        dialog ever appear. Sane only because the filesystem Jail — not
        Claude's permission system — is the safety boundary here.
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

    gitlabTokenFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Runtime-readable path to a GitLab token (e.g. /run/agenix/gitlab-token).
        When set, the launcher reads it and forwards GITLAB_TOKEN into the jail
        so the agent can reach a GitLab API — including one only routable over a
        VPN, since the jail shares the host's network namespace. The path is
        baked, never the secret.

        API access only. Unlike githubTokenFile this wires no git credential
        helper, so `git push` over HTTPS is not authenticated and
        GIT_CONFIG_COUNT is left alone. Push, if wanted later, is cheaper over
        SSH by IP than by teaching the jail to resolve a split-horizon hostname.

        With openEgress the token is reachable by anything in the jail — scope
        it narrowly. Best-effort: a missing/unreadable file at launch is a
        non-fatal skip (prints a stderr note), so it is safe to set this path
        before the secret exists. null (the default) wires nothing.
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

    codexEnable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Install `slop-3`, a jailed Codex CLI launcher using the same open-egress,
        live-Nix, skills, GitHub-token, and GitLab-token policy as slop-1/2.
        Codex authentication is persisted separately under
        ~/.local/state/codex/identity.
      '';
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
      {
        assertion = cfg.installBaseCommand || cfg.perAccountCommands;
        message = ''
          programs.slop installs no command: installBaseCommand and
          perAccountCommands are both false. Enable at least one.
        '';
      }
      {
        assertion = !cfg.perAccountCommands || cfg.accounts != { };
        message = ''
          programs.slop.perAccountCommands is set but no accounts are declared,
          so no slop-<account> command would be built. Declare programs.slop.accounts.
        '';
      }
    ];
    environment.systemPackages =
      lib.optional cfg.installBaseCommand slopCmd
      ++ lib.optionals cfg.perAccountCommands perAccountCmds
      ++ lib.optional cfg.codexEnable slop3;
  };
}
