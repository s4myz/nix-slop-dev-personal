{
  pkgs,
  sandboxed,
  prereqGuidance,
  defaultProfile,
  jail,
  shared,
}:

# Linux-specific Slop Env assembly. NixOS prereq checks (auditd +
# NOPASSWD-sudo) live here. The non-NixOS-Linux variant lands in slice 20.
#
# Produces { mkShell; mkBins; } consumed by lib/slop-env/default.nix.

let
  lib = pkgs.lib;

  # Sentinel projectName for the zero-touch apps path. When mkBins is
  # called with no projectName (the default), the jail's cfgDir paths
  # contain this string and the wrapper-bins sed-substitute it with
  # basename "$PWD" at invocation. Concrete callers (the claude-code
  # template) pass projectName explicitly and the wrapper exec's the
  # jail directly with no substitution.
  projectNamePlaceholder = "__SLOP_ENV_PROJECT_NAME__";

  mkBins =
    {
      projectName ? projectNamePlaceholder,
      agent ? defaultProfile,
      rulesDir ? ./defaults/rules,
      skillsDir ? null,
      agentMdFile ? ./defaults/CLAUDE.md,
      # Local AI module option ({ enable; settings = { endpoints }; }), forwarded
      # to the pi/opencode profile builders. Default {} (disabled) emits no local
      # AI, byte-identical to today. No-op for the Claude profile.
      localAi ? { },
      basePkgs ? shared.defaultBasePkgs,
      projectPkgs ? [ ],
      projectEnv ? { },
      extraCombinators ? [ ],
      extraShellHook ? "",
      extraSandboxedEnvForwards ? [ ],
      # ADR-0014 per-Account credential isolation. `accounts` is the closed,
      # Nix-declared registry ({ <name> = { type = "oauth"|"apikey"; keyFile?; }; });
      # `defaultAccount` is the project default selected when no launch-time
      # NIX_SLOP_DEV_ACCOUNT override is given. Empty `accounts` (the default)
      # reproduces today's single shared-credential behaviour byte-for-byte.
      accounts ? { },
      defaultAccount ? null,
      # Open egress (ADR-0016, default OFF). When true the claude launcher
      # passes `--open-egress` to sandboxed instead of the Anthropic --allow
      # flags, dropping the IP filter so the agent can reach any host. The
      # restricted jail-shell is intentionally unaffected (it stays the
      # secret-safe escape hatch). Consumed only in the built-in claude arm
      # below; the pi/opencode profile builders keep their own allow lists.
      openEgress ? false,
      # Live nix in the jail (ADR-0017, default OFF, NixOS-only). When true,
      # mkJailCombinators binds /nix/store (ro) + the nix daemon socket so the
      # in-jail `nix` talks to the host daemon and `nix shell nixpkgs#X` works.
      # The agent becomes an untrusted nix client. Consumed only in the
      # built-in claude arm.
      nixInJail ? false,
      # GitHub token wire-in (ADR-0019, default OFF). A runtime-readable path to
      # a GitHub token (e.g. /run/agenix/gh-token, or a fine-grained PAT file).
      # The path is baked, never the secret. When set, the launcher reads it and
      # forwards GH_TOKEN / GITHUB_TOKEN into the jail (+ a github.com git
      # credential helper, see shared.nix) so the agent can push to private
      # repos in long-running, unattended sessions. With open egress this token
      # is reachable by anything in the jail — prefer a narrowly-scoped PAT.
      # Best-effort: a missing/unreadable file at launch is a non-fatal skip
      # (launches without push auth, prints a stderr note), so it is safe to set
      # this before the secret exists.
      githubTokenFile ? null,
      # GitLab token wire-in (default OFF). Same contract as githubTokenFile:
      # runtime-readable path, baked path never the secret, best-effort skip on
      # a missing file. Narrower in scope — it forwards GITLAB_TOKEN for API
      # access only and wires no git credential helper.
      gitlabTokenFile ? null,
      # Cross-project login persistence (ADR-0020, default OFF, Linux-only).
      # When true, the login identity (.claude.json: oauthAccount, onboarding)
      # is grafted from the shared / per-Account source like the token, so one
      # OAuth login carries across every project instead of re-prompting per
      # project. Default false keeps the combinator list + launchers
      # byte-identical; the personal posture (slop module / example) opts in.
      shareIdentityFile ? false,
      # Always launch in bypass-permissions mode (default OFF). When true the
      # jail-written settings.json sets permissions.defaultMode =
      # "bypassPermissions" and skipDangerousModePermissionPrompt = true, so
      # every session starts with permission prompts off and the bypass
      # warning dialog never appears. Only sane because the Jail (not
      # Claude's permission prompts) is the safety boundary. Claude-profile
      # only; default false passes the profile settings through byte-identical.
      bypassPermissions ? false,
    }:
    # Profiles that supply their own Linux builder (e.g. pi) take it; Claude is
    # the built-in default path below, kept byte-identical (ADR-0009).
    if agent ? mkLinuxBins then
      agent.mkLinuxBins {
        inherit
          projectName
          rulesDir
          skillsDir
          agentMdFile
          localAi
          basePkgs
          projectPkgs
          projectEnv
          extraCombinators
          extraShellHook
          extraSandboxedEnvForwards
          openEgress
          nixInJail
          githubTokenFile
          gitlabTokenFile
          ;
        engine = {
          inherit
            pkgs
            lib
            jail
            sandboxed
            prereqGuidance
            projectNamePlaceholder
            ;
        };
      }
    else if agent.name != "claude" then
      throw "slopEnv (linux): agent '${agent.name}' provides no mkLinuxBins builder"
    else
      let
        claudeMd = agent.mkContext { inherit agentMdFile rulesDir; };
        # bypassPermissions merges its two keys into the profile settings;
        # claude reads the jail-written settings.json as userSettings (via
        # CLAUDE_CONFIG_DIR), which is where it looks for both.
        claudeSettings =
          if bypassPermissions then
            let
              baseSettings = builtins.fromJSON agent.settings;
            in
            builtins.toJSON (
              baseSettings
              // {
                skipDangerousModePermissionPrompt = true;
                permissions = (baseSettings.permissions or { }) // {
                  defaultMode = "bypassPermissions";
                };
              }
            )
          else
            agent.settings;

        jailCombinators =
          (agent.mkJailCombinators (
            {
              inherit
                jail
                projectName
                skillsDir
                claudeMd
                claudeSettings
                basePkgs
                projectPkgs
                projectEnv
                nixInJail
                shareIdentityFile
                ;
              # write-text is a read-only bind mount here, and claude saves
              # settings.json atomically (tmp + rename), which EBUSYs onto a
              # mount point — so /effort, permission grants and theme changes
              # all fail to save. Seed a writable copy instead; Darwin's
              # write-text is a symlink and needs no such thing.
              seedSettingsWritable = true;
              # ADR-0019: forward GH_TOKEN + configure the git credential helper
              # only when a token file is configured (byte-identical when off).
              githubTokenForward = githubTokenFile != null;
              # Same gate for GITLAB_TOKEN (API only, no credential helper).
              gitlabTokenForward = gitlabTokenFile != null;
            }
            # When Accounts are declared, bake the __SLOP_ENV_ACCOUNT__
            # placeholder into the per-Account session root and credential
            # source; the launcher sed-substitutes it at invocation. Omitted
            # entirely with no Accounts, so the combinator list is byte-identical.
            // lib.optionalAttrs accountsActive {
              accountSessionSuffix = "/${accountPlaceholder}";
              accountCredFile = "~/.local/state/claude/accounts/${accountPlaceholder}/.credentials.json";
              # ADR-0020: per-Account login identity, cross-project.
              accountIdentityFile = "~/.local/state/claude/accounts/${accountPlaceholder}/.claude.json";
            }
          ))
          ++ extraCombinators;

        jailedClaude = jail agent.jailedName agent.package jailCombinators;
        jailedShell = jail "jailed-shell" pkgs.bashInteractive jailCombinators;

        # Linux currently has one sandboxed wrapper for both jails (slice 21
        # adds Darwin's per-jail variant).
        sandboxedPackages = [ sandboxed ];

        usesPlaceholder = projectName == projectNamePlaceholder;

        # Egress flags substituted into the four claude launcher sites (the two
        # `claude` writeShellScriptBin arms and the two shellHook claude()
        # variants). Default: the Anthropic allowlist, byte-identical to before.
        # openEgress: a single --open-egress, which the sandboxed wrapper reads
        # to drop the IP filter entirely (ADR-0016).
        egressFlags =
          if openEgress then
            "--open-egress"
          else
            "--allow api.anthropic.com --allow platform.claude.com --allow 2607:6bc0::/32";

        # ADR-0014: Accounts are opt-in. Declaring any Account switches this
        # Slop Env into the per-Account regime; an empty registry leaves every
        # emitted string untouched (byte-identical no-Account path).
        accountsActive = accounts != { };
        accountNames = builtins.attrNames accounts;
        # Account names ride unquoted into the registry-membership for-loop, the
        # apikey case pattern, the sed replacement, and the per-Account paths.
        # Constrain them to the same safe charset as PROJECT_NAME so a name can
        # never smuggle shell metacharacters, the sed delimiter, whitespace, or a
        # path separator — a deny-by-default registry refused at eval, not
        # misbehaving at launch. Vacuously true for an empty registry, so the
        # no-Account derivation is unchanged.
        accountNamesValid = builtins.all (name: builtins.match "[A-Za-z0-9._-]+" name != null) accountNames;
        # Runtime placeholder for the resolved Account, baked into the jailed
        # binary's destination paths and sed-substituted by the launcher. The
        # sed is slash-anchored ("/__SLOP_ENV_ACCOUNT__") so it rewrites the
        # /projects/<proj>/ and /accounts/ DEST paths but never the dash-form
        # write-text SOURCE store names — the same anchoring the projectName
        # placeholder relies on (see placeholderPreamble).
        accountPlaceholder = "__SLOP_ENV_ACCOUNT__";
        # defaultAccount may be null (no project default → the launch-time
        # override is mandatory). Rendered into the launcher as the `:-` fallback.
        defaultAccountStr = if defaultAccount == null then "" else defaultAccount;

        # Deny-by-default Account resolution + validation, run at the very top
        # of every in-scope launcher before any state dir is touched or the
        # jail is exec'd. Resolves NIX_SLOP_DEV_ACCOUNT (else the project
        # default) and refuses to launch if the result is empty or not in the
        # baked registry — matching the jail/Sandbox deny-by-default posture.
        # Empty when no Accounts are declared, so launchers stay byte-identical.
        accountResolveValidate = lib.optionalString accountsActive ''
          SLOP_ACCOUNT="''${NIX_SLOP_DEV_ACCOUNT:-${defaultAccountStr}}"
          if [ -z "$SLOP_ACCOUNT" ]; then
            printf 'error: no Account selected. Set NIX_SLOP_DEV_ACCOUNT or a defaultAccount (known Accounts: %s).\n' "${lib.concatStringsSep " " accountNames}" >&2
            exit 1
          fi
          _slop_acct_ok=0
          for _slop_a in ${lib.concatStringsSep " " accountNames}; do
            if [ "$_slop_a" = "$SLOP_ACCOUNT" ]; then _slop_acct_ok=1; fi
          done
          if [ "$_slop_acct_ok" -ne 1 ]; then
            printf 'error: Account %s is not declared in this Slop Env (known Accounts: %s). Refusing to launch.\n' "$SLOP_ACCOUNT" "${lib.concatStringsSep " " accountNames}" >&2
            exit 1
          fi
        '';

        # Runtime ANTHROPIC_API_KEY resolution for apikey Accounts. The
        # registry's keyFile PATH is baked (never the secret); the launcher
        # reads it at invocation, exports the key into the launch subshell only,
        # and sets SLOP_API_KEY_FWD so the caller adds `-e ANTHROPIC_API_KEY` to
        # sandboxed. oauth Accounts fall through the default arm (no key). The
        # key never enters the store and never escapes the launch subshell.
        apiKeyCase =
          let
            apikeyArm =
              name:
              let
                acct = accounts.${name};
              in
              lib.optionalString ((acct.type or "oauth") == "apikey") ''
                ${name})
                  if [ -r "${acct.keyFile}" ]; then
                    ANTHROPIC_API_KEY="$(${pkgs.coreutils}/bin/cat "${acct.keyFile}")"
                    export ANTHROPIC_API_KEY
                    SLOP_API_KEY_FWD="-e ANTHROPIC_API_KEY"
                  else
                    printf 'error: Account %s keyFile %s is not readable.\n' "$SLOP_ACCOUNT" "${acct.keyFile}" >&2
                    exit 1
                  fi
                  ;;
              '';
          in
          ''
            SLOP_API_KEY_FWD=""
            case "$SLOP_ACCOUNT" in
            ${lib.concatStrings (map apikeyArm accountNames)}*) ;;
            esac
          '';

        # ADR-0019 GitHub token resolution, emitted into every launch preamble
        # (Account or not). Reads the baked githubTokenFile path at invocation,
        # exports GH_TOKEN / GITHUB_TOKEN into the launch subshell only, and sets
        # SLOP_GH_TOKEN_FWD so the caller adds `-e GH_TOKEN -e GITHUB_TOKEN` to
        # sandboxed. The token never enters the store and never escapes the
        # launch subshell. Empty when no token is configured, so every launcher
        # stays byte-identical to the no-token build.
        #
        # Best-effort, NOT fail-closed (unlike apiKeyCase, where a missing key
        # means the account can't auth at all): pushing to private repos is an
        # optional add-on, so a missing/unreadable token is a non-fatal skip —
        # print a one-line note to stderr and launch exactly as a no-token build
        # would (SLOP_GH_TOKEN_FWD stays empty). This lets you point
        # githubTokenFile at a path before the secret exists; the moment a
        # readable token appears there, the next launch picks it up.
        #
        # Leading blank line, no trailing newline: appended at a preamble's
        # trailing edge so the empty (no-token) expansion adds zero bytes and
        # the launcher stays byte-identical. Mirrors the extraShellHook idiom.
        githubTokenResolve = lib.optionalString (githubTokenFile != null) ''

          SLOP_GH_TOKEN_FWD=""
          if [ -r "${toString githubTokenFile}" ]; then
            GH_TOKEN="$(${pkgs.coreutils}/bin/cat "${toString githubTokenFile}")"
            export GH_TOKEN
            GITHUB_TOKEN="$GH_TOKEN"
            export GITHUB_TOKEN
            SLOP_GH_TOKEN_FWD="-e GH_TOKEN -e GITHUB_TOKEN"
          else
            printf 'slop: githubTokenFile %s not readable yet — launching without GitHub push auth.\n' "${toString githubTokenFile}" >&2
          fi'';

        # GitLab token resolution — githubTokenResolve's twin, same best-effort
        # contract, exporting GITLAB_TOKEN for API access only. Setting
        # SLOP_GITLAB_TOKEN_FWD here does nothing on its own; tokenFwdRefs below
        # is what actually splices `-e GITLAB_TOKEN` into the sandboxed call,
        # and without that the export is dropped by the jail's `env -i`.
        gitlabTokenResolve = lib.optionalString (gitlabTokenFile != null) ''

          SLOP_GITLAB_TOKEN_FWD=""
          if [ -r "${toString gitlabTokenFile}" ]; then
            GITLAB_TOKEN="$(${pkgs.coreutils}/bin/cat "${toString gitlabTokenFile}")"
            export GITLAB_TOKEN
            SLOP_GITLAB_TOKEN_FWD="-e GITLAB_TOKEN"
          else
            printf 'slop: gitlabTokenFile %s not readable yet — launching without GitLab API auth.\n' "${toString gitlabTokenFile}" >&2
          fi'';

        # ADR-0020 identity-source seed line. When identity is shared across
        # projects the graft SOURCE (per-Account `$_slop_cred_dir` or the shared
        # dir) must exist before the bind; otherwise keep the original
        # per-project seed verbatim so the no-share build is byte-identical.
        identitySeed =
          onSourceDir:
          if shareIdentityFile then
            ''[ -s "${onSourceDir}/.claude.json" ] || echo '{}' > "${onSourceDir}/.claude.json"''
          else
            ''[ -s "$CLAUDE_CONFIG_DIR/.claude.json" ] || echo '{}' > "$CLAUDE_CONFIG_DIR/.claude.json"'';
        # The `-e <VAR>` arguments the claude wrappers splice into the sandboxed
        # call, one segment per configured token file. Each is empty (and its
        # reference omitted) when that token is unset, so the no-token and
        # GitHub-only launchers stay byte-identical. Concatenated here rather
        # than added at each of the six call sites — a forwarded var that never
        # reaches this string is silently dropped by the jail's `env -i`.
        tokenFwdRefs =
          lib.optionalString (githubTokenFile != null) "$SLOP_GH_TOKEN_FWD "
          + lib.optionalString (gitlabTokenFile != null) "$SLOP_GITLAB_TOKEN_FWD ";

        # Per-Account launch preamble (only emitted when Accounts are active).
        # After resolving + validating the Account, it points the session env
        # at the per Account-and-project root, ensures the per-Account
        # credential dir exists (so the graft source is present), and rewrites
        # the jailed launcher's __SLOP_ENV_ACCOUNT__ placeholder to the resolved
        # Account — slash-anchored so only DEST paths (/projects/<proj>/<acct>/
        # and /accounts/<acct>/) are touched, never the dash-form write-text
        # SOURCE store names. The result is left in "$SLOP_LAUNCHER" for the
        # caller to exec. `jailedSrc` is a shell expression yielding the source
        # jailed launcher; `jailedName` names the materialised copy.
        accountLaunchPrep = jailedSrc: jailedName: ''
          ${accountResolveValidate}export CLAUDE_CONFIG_DIR="$HOME/.local/state/claude/projects/${projectName}/$SLOP_ACCOUNT"
          export TMPDIR="$CLAUDE_CONFIG_DIR/tmp"
          export CLAUDE_EXCHANGE_DIR="$CLAUDE_CONFIG_DIR/exchange"
          _slop_cred_dir="$HOME/.local/state/claude/accounts/$SLOP_ACCOUNT"
          mkdir -p "$CLAUDE_CONFIG_DIR" "$_slop_cred_dir" "$TMPDIR" "$CLAUDE_EXCHANGE_DIR"
          touch "$_slop_cred_dir/.credentials.json"
          ${identitySeed "$_slop_cred_dir"}
          SLOP_LAUNCH_DIR=$(${pkgs.coreutils}/bin/mktemp -d -t slop-env.XXXXXX)
          trap '${pkgs.coreutils}/bin/rm -rf "$SLOP_LAUNCH_DIR"' EXIT
          SLOP_LAUNCHER="$SLOP_LAUNCH_DIR/${jailedName}"
          ${pkgs.gnused}/bin/sed 's|/__SLOP_ENV_ACCOUNT__|/'"$SLOP_ACCOUNT"'|g' ${jailedSrc} > "$SLOP_LAUNCHER"
          ${pkgs.coreutils}/bin/chmod +x "$SLOP_LAUNCHER"
          ${apiKeyCase}${githubTokenResolve}${gitlabTokenResolve}'';

        # ADR-0018 hybrid preamble for the GLOBAL launcher path: resolve an
        # Account AND a runtime projectName from $PWD, so one baked config works
        # in every directory (the `slop <account>` command). Only emitted when
        # accountsActive && usesPlaceholder — previously refused at eval. Both
        # placeholders are baked into the jailed binary (cfgDir =
        # projects/__SLOP_ENV_PROJECT_NAME__/__SLOP_ENV_ACCOUNT__ via shared.nix +
        # accountSessionSuffix, and accountCredFile = accounts/__SLOP_ENV_ACCOUNT__),
        # so two slash-anchored seds resolve it. Both patterns anchor on a slash
        # ("/projects/<ph>", "/__SLOP_ENV_ACCOUNT__") so neither rewrites the
        # dash-form write-text SOURCE store names — the invariant the single-
        # placeholder preambles already rely on.
        placeholderAccountLaunchPrep = jailedSrc: jailedName: ''
          ${accountResolveValidate}PROJECT_NAME="''${NIX_SLOP_DEV_PROJECT_NAME:-$(basename "$PWD")}"
          PROJECT_NAME="''${PROJECT_NAME//[^A-Za-z0-9._-]/_}"
          export CLAUDE_CONFIG_DIR="$HOME/.local/state/claude/projects/$PROJECT_NAME/$SLOP_ACCOUNT"
          export TMPDIR="$CLAUDE_CONFIG_DIR/tmp"
          export CLAUDE_EXCHANGE_DIR="$CLAUDE_CONFIG_DIR/exchange"
          _slop_cred_dir="$HOME/.local/state/claude/accounts/$SLOP_ACCOUNT"
          mkdir -p "$CLAUDE_CONFIG_DIR" "$_slop_cred_dir" "$TMPDIR" "$CLAUDE_EXCHANGE_DIR"
          touch "$_slop_cred_dir/.credentials.json"
          ${identitySeed "$_slop_cred_dir"}
          SLOP_LAUNCH_DIR=$(${pkgs.coreutils}/bin/mktemp -d -t slop-env.XXXXXX)
          trap '${pkgs.coreutils}/bin/rm -rf "$SLOP_LAUNCH_DIR"' EXIT
          SLOP_LAUNCHER="$SLOP_LAUNCH_DIR/${jailedName}"
          ${pkgs.gnused}/bin/sed \
            -e "s|/projects/${projectNamePlaceholder}|/projects/$PROJECT_NAME|g" \
            -e 's|/__SLOP_ENV_ACCOUNT__|/'"$SLOP_ACCOUNT"'|g' \
            ${jailedSrc} > "$SLOP_LAUNCHER"
          ${pkgs.coreutils}/bin/chmod +x "$SLOP_LAUNCHER"
          ${apiKeyCase}${githubTokenResolve}${gitlabTokenResolve}'';

        # Account-prep selector: the runtime-projectName hybrid on the global
        # (placeholder) path, the eval-baked-projectName prep on the template
        # path. For !usesPlaceholder this is exactly accountLaunchPrep, so the
        # concrete-projectName account launchers stay byte-identical.
        acctPrep = if usesPlaceholder then placeholderAccountLaunchPrep else accountLaunchPrep;

        # First-run state dir + credential bootstrap. Idempotent on every
        # invocation. Matches today's shellHook (slice 18.3). `.claude.json`
        # is initialised with `{}` (not bare `touch`) so claude doesn't
        # hit "JSON Parse error: Unexpected EOF" on first read — HITL
        # 2026-06-19.
        bootstrapBlock = ''
          CLAUDE_SHARED_DIR="$HOME/.local/state/claude/shared"
          # Host-visible Scratch (TMPDIR) and Exchange (CLAUDE_EXCHANGE_DIR) —
          # see CONTEXT.md. Exported here and forwarded into the jail
          # (try-fwd-env in shared.nix) so the agent's temp and the handoff
          # channel land in host-reachable, rw-bound dirs instead of the
          # jail-private /tmp. mkdir host-side so they're browsable pre-launch.
          export TMPDIR="$CLAUDE_CONFIG_DIR/tmp"
          export CLAUDE_EXCHANGE_DIR="$CLAUDE_CONFIG_DIR/exchange"
          mkdir -p "$CLAUDE_CONFIG_DIR" "$CLAUDE_SHARED_DIR" "$TMPDIR" "$CLAUDE_EXCHANGE_DIR"
          touch "$CLAUDE_SHARED_DIR/.credentials.json"
          ${identitySeed "$CLAUDE_SHARED_DIR"}${githubTokenResolve}${gitlabTokenResolve}
        '';

        # Per-invocation projectName resolution + sed-substitution of the
        # jail's launch script. Materialised in a tempdir because /nix/store
        # is read-only. The launch script's other /nix/store references
        # (bwrap, the jailed binary, combinator data) are untouched and
        # resolve normally after exec.
        #
        # The sed pattern is anchored on `/projects/` (with slashes) so it
        # only touches DESTINATION paths inside the jail
        # (~/.local/state/claude/projects/<placeholder>/...) and leaves the
        # SOURCE store paths of write-text artifacts alone — those have
        # names like `jail-write-text--.local-state-claude-projects-<placeholder>-...`
        # (dash-separated, no slashes) and were built with the placeholder
        # baked into the store name. Broad substitution would rename the
        # source path to one that doesn't exist on disk and bwrap fails
        # with "Can't find source path".
        placeholderPreamble = jailBinary: ''
          PROJECT_NAME="''${NIX_SLOP_DEV_PROJECT_NAME:-$(basename "$PWD")}"
          # Sanitise so the basename can't smuggle shell metacharacters or
          # sed delimiters into the substitution. Keep alnum + . _ -
          PROJECT_NAME="''${PROJECT_NAME//[^A-Za-z0-9._-]/_}"
          export CLAUDE_CONFIG_DIR="$HOME/.local/state/claude/projects/$PROJECT_NAME"
          ${bootstrapBlock}
          SLOP_LAUNCH_DIR=$(${pkgs.coreutils}/bin/mktemp -d -t slop-env.XXXXXX)
          trap '${pkgs.coreutils}/bin/rm -rf "$SLOP_LAUNCH_DIR"' EXIT
          SLOP_LAUNCHER="$SLOP_LAUNCH_DIR/${baseNameOf jailBinary}"
          ${pkgs.gnused}/bin/sed "s|/projects/${projectNamePlaceholder}|/projects/$PROJECT_NAME|g" \
            ${jailBinary} > "$SLOP_LAUNCHER"
          ${pkgs.coreutils}/bin/chmod +x "$SLOP_LAUNCHER"
        '';

        # Concrete-projectName preamble: cfgDir is baked at Nix-eval time.
        # Still bootstrap state dirs so a fresh host doesn't error on
        # missing credentials.json.
        concretePreamble = ''
          export CLAUDE_CONFIG_DIR="$HOME/.local/state/claude/projects/${projectName}"
          ${bootstrapBlock}
        '';

        # PATH-binary wrappers used by apps.${system}.{claude,jail-shell}
        # (ADR-0005 zero-touch entry points). The template's mkShell still
        # uses a shell function + alias inside shellHook (preserving slice
        # 17's byte-equality) — these are an additive surface for apps and
        # for whoever wants survival across host-shell exec.
        claude = pkgs.writeShellScriptBin "claude" (
          if usesPlaceholder && accountsActive then
            # Global launcher path (ADR-0018): runtime projectName + Account.
            ''
              set -euo pipefail
              ${placeholderAccountLaunchPrep "${jailedClaude}/bin/jailed-claude" "jailed-claude"}
              exec ${sandboxed}/bin/sandboxed -q ${egressFlags} \
                -e CLAUDE_CONFIG_DIR -e TMPDIR -e CLAUDE_EXCHANGE_DIR \
                $SLOP_API_KEY_FWD ${tokenFwdRefs}${pkgs.util-linux}/bin/setpriv --ambient-caps=-sys_nice -- \
                "$SLOP_LAUNCHER" "$@"
            ''
          else if usesPlaceholder then
            ''
              set -euo pipefail
              ${placeholderPreamble "${jailedClaude}/bin/jailed-claude"}
              exec ${sandboxed}/bin/sandboxed -q ${egressFlags} \
                -e CLAUDE_CONFIG_DIR -e TMPDIR -e CLAUDE_EXCHANGE_DIR \
                ${tokenFwdRefs}${pkgs.util-linux}/bin/setpriv --ambient-caps=-sys_nice -- \
                "$SLOP_LAUNCHER" "$@"
            ''
          else
            ''
              set -euo pipefail
              ${
                if accountsActive then
                  accountLaunchPrep "${jailedClaude}/bin/jailed-claude" "jailed-claude"
                else
                  concretePreamble
              }
              exec ${sandboxed}/bin/sandboxed -q ${egressFlags} \
                -e CLAUDE_CONFIG_DIR -e TMPDIR -e CLAUDE_EXCHANGE_DIR \
                ${lib.optionalString accountsActive "$SLOP_API_KEY_FWD "}${tokenFwdRefs}${pkgs.util-linux}/bin/setpriv --ambient-caps=-sys_nice -- \
                ${if accountsActive then ''"$SLOP_LAUNCHER"'' else "${jailedClaude}/bin/jailed-claude"} "$@"
            ''
        );

        # Slice 21 parity with Darwin's sandboxed-jailed-shell: Linux's
        # jail-shell is also network-confined by the sandboxed wrapper. No
        # per-invocation --allow flags — the persistent host whitelist
        # (`sandboxed --wl-add`/`--wl-del`) is honoured so users who've
        # curated allows already see them apply.
        jail-shell = pkgs.writeShellScriptBin "jail-shell" (
          if usesPlaceholder && accountsActive then
            # Global launcher path (ADR-0018): runtime projectName + Account.
            # No egress flags / API-key forward — jail-shell stays the
            # restricted, network-confined escape hatch (mirrors the concrete
            # account arm below).
            ''
              set -euo pipefail
              ${placeholderAccountLaunchPrep "${jailedShell}/bin/jailed-shell" "jailed-shell"}
              exec ${sandboxed}/bin/sandboxed -q \
                -e CLAUDE_CONFIG_DIR -e TMPDIR -e CLAUDE_EXCHANGE_DIR -- \
                ${pkgs.util-linux}/bin/setpriv --ambient-caps=-sys_nice -- \
                "$SLOP_LAUNCHER" "$@"
            ''
          else if usesPlaceholder then
            ''
              set -euo pipefail
              ${placeholderPreamble "${jailedShell}/bin/jailed-shell"}
              exec ${sandboxed}/bin/sandboxed -q \
                -e CLAUDE_CONFIG_DIR -e TMPDIR -e CLAUDE_EXCHANGE_DIR -- \
                ${pkgs.util-linux}/bin/setpriv --ambient-caps=-sys_nice -- \
                "$SLOP_LAUNCHER" "$@"
            ''
          else
            ''
              set -euo pipefail
              ${
                if accountsActive then
                  accountLaunchPrep "${jailedShell}/bin/jailed-shell" "jailed-shell"
                else
                  concretePreamble
              }
              exec ${sandboxed}/bin/sandboxed -q \
                -e CLAUDE_CONFIG_DIR -e TMPDIR -e CLAUDE_EXCHANGE_DIR -- \
                ${pkgs.util-linux}/bin/setpriv --ambient-caps=-sys_nice -- \
                ${if accountsActive then ''"$SLOP_LAUNCHER"'' else "${jailedShell}/bin/jailed-shell"} "$@"
            ''
        );

        shellHook = # sh
          ''
            # Project unique config
            export CLAUDE_CONFIG_DIR="$HOME/.local/state/claude/projects/${projectName}"
            export CLAUDE_SHARED_DIR="$HOME/.local/state/claude/shared"
            # Host-visible Scratch + Exchange (see CONTEXT.md). Exported in the
            # outer dev shell too so the user can `cd "$CLAUDE_EXCHANGE_DIR"`
            # and drop files in for the agent to ingest.
            export TMPDIR="$CLAUDE_CONFIG_DIR/tmp"
            export CLAUDE_EXCHANGE_DIR="$CLAUDE_CONFIG_DIR/exchange"
            mkdir -p "$CLAUDE_CONFIG_DIR" "$CLAUDE_SHARED_DIR" "$TMPDIR" "$CLAUDE_EXCHANGE_DIR"
            touch "$CLAUDE_SHARED_DIR/.credentials.json"
            ${identitySeed "$CLAUDE_SHARED_DIR"}

            # Setup checks
            _setup_ok=1

            # Sandbox/Jail prerequisites (auditd + NOPASSWD sudo for the
            # privileged tool set). slop-prereq-guidance picks distro-aware
            # advice based on /etc/NIXOS — on NixOS it points at the
            # security.sandboxed module; elsewhere it points at setup-linux.
            ${prereqGuidance}/bin/slop-prereq-guidance || _setup_ok=0

            # Check Claude credentials
            if [ ! -s "$CLAUDE_SHARED_DIR/.credentials.json" ]; then
            	printf '\033[1;36mℹ Claude Code credentials not found.\033[0m\n'
            	printf '  Run claude to complete OAuth login on first use.\n\n'
            	_setup_ok=0
            fi

            if [ "$_setup_ok" -eq 1 ]; then
            	printf '\033[1;32m✓\033[0m Jailed claude ready. Run \033[1mclaude\033[0m to start.\n'
            fi
            printf '\033[1;36mℹ\033[0m Exchange files with the agent via \033[1m%s\033[0m\n' "$CLAUDE_EXCHANGE_DIR"${
              lib.optionalString (extraShellHook != "") "\n${extraShellHook}"
            }

            # Jailed Claude Code
            claude() {
            	mkdir -p "$CLAUDE_CONFIG_DIR" "$CLAUDE_SHARED_DIR" "$TMPDIR" "$CLAUDE_EXCHANGE_DIR"
            	touch "$CLAUDE_SHARED_DIR/.credentials.json"
            	${identitySeed "$CLAUDE_SHARED_DIR"}${githubTokenResolve}${gitlabTokenResolve}
            	sandboxed -q ${egressFlags} \
            		-e CLAUDE_CONFIG_DIR -e TMPDIR -e CLAUDE_EXCHANGE_DIR \
            		${
                lib.concatMapStrings (v: "-e ${v} \\\n\t\t") extraSandboxedEnvForwards
              }${tokenFwdRefs}setpriv --ambient-caps=-sys_nice -- jailed-claude "$@"
            }
            alias jail-shell="sandboxed -q -e CLAUDE_CONFIG_DIR -e TMPDIR -e CLAUDE_EXCHANGE_DIR -- setpriv --ambient-caps=-sys_nice -- jailed-shell"${lib.optionalString accountsActive ''


              # ADR-0014: per-Account launchers override the single-credential
              # ones above when this Slop Env declares Accounts. Each runs in a
              # subshell so a deny-by-default refusal (or a per-launch Account
              # override) never leaks env or kills the interactive dev shell. The
              # jailed launcher is resolved off PATH and Account-rewritten per run.
              claude() {
              	(
              		${acctPrep ''"$(command -v jailed-claude)"'' "jailed-claude"}sandboxed -q ${egressFlags} \
              			-e CLAUDE_CONFIG_DIR -e TMPDIR -e CLAUDE_EXCHANGE_DIR \
              			${
                   lib.concatMapStrings (v: "-e ${v} ") extraSandboxedEnvForwards
                 }$SLOP_API_KEY_FWD ${tokenFwdRefs}setpriv --ambient-caps=-sys_nice -- "$SLOP_LAUNCHER" "$@"
              	)
              }
              # A function shares the jail-shell name with the alias above; the
              # alias would win at the prompt, so drop it before defining ours.
              unalias jail-shell 2>/dev/null || true
              jail-shell() {
              	(
              		${acctPrep ''"$(command -v jailed-shell)"'' "jailed-shell"}sandboxed -q -e CLAUDE_CONFIG_DIR -e TMPDIR -e CLAUDE_EXCHANGE_DIR -- \
              			setpriv --ambient-caps=-sys_nice -- "$SLOP_LAUNCHER" "$@"
              	)
              }''}
          '';
      in
      # Deny-by-default eval-time guards. Both vacuously pass when no Accounts
      # are declared, so the no-Account derivation is unchanged.
      # (1) Account names ride into shell/sed/path contexts — constrain charset.
      assert lib.assertMsg accountNamesValid
        "slopEnv (linux): Account names must match [A-Za-z0-9._-]+ (got: ${lib.concatStringsSep ", " accountNames}). Other characters can corrupt the launcher's shell/sed/path handling.";
      # (2) ADR-0018 lifts ADR-0014's "Accounts require a concrete projectName"
      # restriction: the placeholder launcher now resolves BOTH the projectName
      # (from $PWD) and the Account placeholders, so accounts + placeholder is a
      # supported path (the global `slop <account>` command). The zero-touch
      # apps in flake.nix still build from `mkBins {}` (no accounts), so a
      # prebuilt app keeps single-credential behaviour — accounts arrive only
      # via a consumer-built bin (the slop command / a template).
      {
        # Output keys are agent-neutral (ADR-0009): `agent` is the wrapper bin,
        # `jailedAgent` the jailed agent derivation — the local bindings keep
        # their historical claude names since this is the built-in claude path.
        agent = claude;
        jailedAgent = jailedClaude;
        inherit
          jail-shell
          jailedShell
          sandboxedPackages
          shellHook
          ;
      };

  mkShell =
    args:
    let
      # `name` is a mkShell-level convenience (devShell store-path name).
      # Strip it out before forwarding the rest to mkBins, which doesn't
      # use it. Slice 19.5 added this so the nvim template can keep its
      # historical "nvim-claude-devShell" devShell name.
      binArgs = builtins.removeAttrs args [ "name" ];
      bins = mkBins binArgs;
      projectPkgs = args.projectPkgs or [ ];
    in
    pkgs.mkShell {
      name = args.name or "nix-shell";
      packages =
        projectPkgs
        ++ bins.sandboxedPackages
        ++ [
          bins.jailedAgent
          bins.jailedShell
        ];
      inherit (bins) shellHook;
    };
in
{
  inherit mkShell mkBins;
}
