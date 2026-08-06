{ codex-pkg, shared }:

# Linux Codex Agent Profile. Codex keeps user state beneath CODEX_HOME; this
# profile gives every project its own sessions/history while grafting the
# file-backed OAuth cache from a single host-visible identity directory.
# See docs/adr/0023-codex-agent-profile.md.
let
  contextOf =
    { agentMdFile, rulesDir }:
    builtins.replaceStrings
      [ "$CLAUDE_EXCHANGE_DIR" "`slop --shell <account>`" ]
      [ "$CODEX_EXCHANGE_DIR" "`slop-3 --shell`" ]
      (shared.mkContextMd {
        contextMdFile = agentMdFile;
        inherit rulesDir;
      });
in
{
  name = "codex";
  jailedName = "jailed-codex";
  package = codex-pkg;
  mkContext = contextOf;

  mkLinuxBins =
    {
      projectName,
      rulesDir,
      skillsDir,
      agentMdFile,
      basePkgs,
      projectPkgs,
      projectEnv,
      extraCombinators,
      extraShellHook,
      extraSandboxedEnvForwards,
      openEgress ? false,
      nixInJail ? false,
      githubTokenFile ? null,
      gitlabTokenFile ? null,
      engine,
      ...
    }:
    let
      inherit (engine) pkgs lib jail sandboxed prereqGuidance projectNamePlaceholder;
      c = jail.combinators;
      usesPlaceholder = projectName == projectNamePlaceholder;
      codexHome = "~/.local/state/codex/projects/${projectName}";
      accountHome = "~/.local/state/codex/accounts/default";
      context = contextOf { inherit agentMdFile rulesDir; };

      combinators = (with c; [
        network
        time-zone
        mount-cwd
        no-new-session
        (ro-bind "${pkgs.coreutils}/bin/env" "/usr/bin/env")
        (try-readwrite (noescape codexHome))
        # Codex refreshes auth.json in place, so it must be a writable graft.
        (rw-bind (noescape "${accountHome}/auth.json") (noescape "${codexHome}/auth.json"))
        (write-text (noescape "${codexHome}/AGENTS.md") context)
        (try-readwrite (noescape "${codexHome}/sessions"))
        (try-readwrite (noescape "${codexHome}/archived_sessions"))
        (try-readwrite (noescape "${codexHome}/logs"))
        (try-readwrite (noescape "${codexHome}/tmp"))
        (try-readwrite (noescape "${codexHome}/exchange"))
        (try-readwrite (noescape "~/.cache"))
        (try-readwrite (noescape "~/.npm"))
        (try-fwd-env "CODEX_HOME")
        (try-fwd-env "TMPDIR")
        (try-fwd-env "CODEX_EXCHANGE_DIR")
        (set-env "SHELL" "${pkgs.bashInteractive}/bin/bash")
        (set-env "PS1" "\\[\\e[1;31m\\](jail)\\[\\e[0m\\] bash-\\v\\$ ")
        (set-env "WORKTRUNK_WORKTREE_PATH" ".git/slop-worktrees/{{branch|sanitize}}")
        (add-pkg-deps (basePkgs ++ projectPkgs))
      ])
      ++ lib.optional (skillsDir != null) (c.ro-bind "${skillsDir}" (c.noescape "~/.agents/skills"))
      ++ lib.optionals nixInJail [
        (c.ro-bind "/nix/store" "/nix/store")
        (c.try-rw-bind "/nix/var/nix/daemon-socket/socket" "/nix/var/nix/daemon-socket/socket")
        (c.set-env "NIX_REMOTE" "daemon")
        (c.runtime-deep-ro-bind "/etc/nix")
        (c.try-readwrite (c.noescape "~/.local/state/nix"))
      ]
      ++ lib.optionals (githubTokenFile != null) [
        (c.try-fwd-env "GH_TOKEN")
        (c.try-fwd-env "GITHUB_TOKEN")
        (c.set-env "GIT_CONFIG_COUNT" "1")
        (c.set-env "GIT_CONFIG_KEY_0" "credential.https://github.com.helper")
        (c.set-env "GIT_CONFIG_VALUE_0" "!gh auth git-credential")
      ]
      ++ lib.optional (gitlabTokenFile != null) (c.try-fwd-env "GITLAB_TOKEN")
      ++ lib.mapAttrsToList (key: value: c.set-env key value) projectEnv
      ++ extraCombinators;

      jailedCodex = jail "jailed-codex" codex-pkg combinators;
      jailedShell = jail "jailed-shell" pkgs.bashInteractive combinators;

      setup = jailBinary: ''
        PROJECT_NAME="''${NIX_SLOP_DEV_PROJECT_NAME:-$(${pkgs.coreutils}/bin/basename "$PWD")}"
        PROJECT_NAME="''${PROJECT_NAME//[^A-Za-z0-9._-]/_}"
        export CODEX_HOME="$HOME/.local/state/codex/projects/$PROJECT_NAME"
        export TMPDIR="$CODEX_HOME/tmp"
        export CODEX_EXCHANGE_DIR="$CODEX_HOME/exchange"
        mkdir -p "$HOME/.local/state/codex/accounts/default" "$CODEX_HOME" "$TMPDIR" "$CODEX_EXCHANGE_DIR"
        touch "$HOME/.local/state/codex/accounts/default/auth.json"
        chmod 600 "$HOME/.local/state/codex/accounts/default/auth.json"
        # SLOP_CODEX_CONFIG_V5: config must remain writable because Codex
        # records project trust/permission grants here. Repair the 0444 empty
        # placeholder emitted by the original write-text implementation.
        if [ -e "$CODEX_HOME/config.toml" ]; then
          chmod u+rw "$CODEX_HOME/config.toml"
        fi
        if [ ! -s "$CODEX_HOME/config.toml" ]; then
          ${pkgs.coreutils}/bin/printf '%s\n' \
            '# SLOP_CODEX_CONFIG_V5' \
            'cli_auth_credentials_store = "file"' \
            'approval_policy = "never"' \
            'sandbox_mode = "danger-full-access"' \
            'web_search = "live"' \
            "" \
            '[tui]' \
            'status_line = ["context-used"]' \
            > "$CODEX_HOME/config.toml"
          chmod 600 "$CODEX_HOME/config.toml"
        fi
        if ${pkgs.gnugrep}/bin/grep -q '^# SLOP_CODEX_CONFIG_V1$' "$CODEX_HOME/config.toml"; then
          ${pkgs.gnused}/bin/sed -i 's/^# SLOP_CODEX_CONFIG_V1$/# SLOP_CODEX_CONFIG_V5/' "$CODEX_HOME/config.toml"
          if ${pkgs.gnugrep}/bin/grep -q '^\[tui\]$' "$CODEX_HOME/config.toml"; then
            ${pkgs.gnused}/bin/sed -i '/^\[tui\]$/a status_line = ["context-used"]' "$CODEX_HOME/config.toml"
          else
            ${pkgs.coreutils}/bin/printf '\n%s\n%s\n' \
              '[tui]' \
              'status_line = ["context-used"]' \
              >> "$CODEX_HOME/config.toml"
          fi
        fi
        if ${pkgs.gnugrep}/bin/grep -q '^# SLOP_CODEX_CONFIG_V2$' "$CODEX_HOME/config.toml"; then
          ${pkgs.gnused}/bin/sed -i \
            -e 's/^# SLOP_CODEX_CONFIG_V2$/# SLOP_CODEX_CONFIG_V5/' \
            -e 's/"context-remaining-percent"/"context-used"/g' \
            "$CODEX_HOME/config.toml"
        fi
        if ${pkgs.gnugrep}/bin/grep -q '^# SLOP_CODEX_CONFIG_V3$' "$CODEX_HOME/config.toml"; then
          ${pkgs.gnused}/bin/sed -i \
            -e 's/^# SLOP_CODEX_CONFIG_V3$/# SLOP_CODEX_CONFIG_V5/' \
            -e 's/"context-remaining"/"context-used"/g' \
            "$CODEX_HOME/config.toml"
        fi
        if ${pkgs.gnugrep}/bin/grep -q '^# SLOP_CODEX_CONFIG_V4$' "$CODEX_HOME/config.toml"; then
          ${pkgs.gnused}/bin/sed -i \
            -e 's/^# SLOP_CODEX_CONFIG_V4$/# SLOP_CODEX_CONFIG_V5/' \
            -e 's/"used-tokens"/"context-used"/g' \
            "$CODEX_HOME/config.toml"
        fi
        SLOP_LAUNCH_DIR=$(${pkgs.coreutils}/bin/mktemp -d -t slop-env.XXXXXX)
        trap '${pkgs.coreutils}/bin/rm -rf "$SLOP_LAUNCH_DIR"' EXIT
        SLOP_LAUNCHER="$SLOP_LAUNCH_DIR/${baseNameOf jailBinary}"
        ${pkgs.gnused}/bin/sed "s|/projects/${projectNamePlaceholder}|/projects/$PROJECT_NAME|g" ${jailBinary} > "$SLOP_LAUNCHER"
        ${pkgs.coreutils}/bin/chmod +x "$SLOP_LAUNCHER"
      '';

      tokenSetup = ''
        ${lib.optionalString (githubTokenFile != null) ''
          if [ -r ${lib.escapeShellArg githubTokenFile} ]; then
            GH_TOKEN="$(${pkgs.coreutils}/bin/tr -d '\\r\\n' < ${lib.escapeShellArg githubTokenFile})"
            export GH_TOKEN GITHUB_TOKEN="$GH_TOKEN"
          else printf 'slop: GitHub token file unavailable; continuing without it\n' >&2; fi
        ''}
        ${lib.optionalString (gitlabTokenFile != null) ''
          if [ -r ${lib.escapeShellArg gitlabTokenFile} ]; then
            GITLAB_TOKEN="$(${pkgs.coreutils}/bin/tr -d '\\r\\n' < ${lib.escapeShellArg gitlabTokenFile})"
            export GITLAB_TOKEN
          else printf 'slop: GitLab token file unavailable; continuing without it\n' >&2; fi
        ''}
      '';
      egress =
        if openEgress then
          "--open-egress"
        else
          "--allow api.openai.com --allow auth.openai.com --allow chatgpt.com --allow platform.openai.com";
      forwards = "-e CODEX_HOME -e TMPDIR -e CODEX_EXCHANGE_DIR "
        + lib.optionalString (githubTokenFile != null) "-e GH_TOKEN -e GITHUB_TOKEN "
        + lib.optionalString (gitlabTokenFile != null) "-e GITLAB_TOKEN ";

      codex = pkgs.writeShellScriptBin "codex" ''
        set -euo pipefail
        ${setup "${jailedCodex}/bin/jailed-codex"}
        ${tokenSetup}
        exec ${sandboxed}/bin/sandboxed -q ${egress} ${forwards}${lib.concatMapStrings (v: "-e ${v} ") extraSandboxedEnvForwards}-- "$SLOP_LAUNCHER" "$@"
      '';
      jail-shell = pkgs.writeShellScriptBin "jail-shell" ''
        set -euo pipefail
        ${setup "${jailedShell}/bin/jailed-shell"}
        exec ${sandboxed}/bin/sandboxed -q ${forwards}-- "$SLOP_LAUNCHER" "$@"
      '';
    in
    {
      agent = codex;
      jailedAgent = jailedCodex;
      inherit jail-shell jailedShell;
      sandboxedPackages = [ sandboxed ];
      shellHook = ''
        ${prereqGuidance}/bin/slop-prereq-guidance || true
        printf 'Jailed Codex ready. Credentials persist in ~/.local/state/codex/accounts/default.\n'
        ${extraShellHook}
      '';
    };
}
