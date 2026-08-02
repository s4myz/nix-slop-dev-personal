{
  description = "Personal multi-account jailed Claude Code (open egress + live nix)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    # Point this at YOUR fork of nix-slop-dev. This branch of this fork carries
    # the personal posture (open egress + live nix + the global launcher).
    nix-slop-dev.url = "github:s4myz/nix-slop-dev-personal?ref=feat/personal-nixos-slop-env";
  };

  outputs =
    { nixpkgs, nix-slop-dev, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      slop = nix-slop-dev.lib.slopEnv pkgs;

      # ── The ONE block you edit ───────────────────────────────────────────
      # Two subscription (OAuth) Accounts, no default so the identity is always
      # explicit. For an API-key Account: { type = "apikey"; keyFile = "/run/agenix/..."; }.
      accounts = {
        personal.type = "oauth";
        work.type = "oauth";
      };
      defaultAccount = null;
      # ─────────────────────────────────────────────────────────────────────

      # Placeholder projectName (omitted) => per-$PWD project isolation, so the
      # built `slop` works from any directory. openEgress + nixInJail are the
      # personal posture (see the security note below). agentMdFile/rulesDir are
      # left at the lib defaults, which already carry the corrected open-egress
      # CLAUDE.md and the always-in-context secret-handling rule.
      bins = slop.mkBins {
        inherit accounts defaultAccount;
        openEgress = true;
        nixInJail = true;
        # One OAuth login per Account, reused across every project directory
        # (ADR-0020) — no re-auth when you switch projects.
        shareIdentityFile = true;
        # ── GitHub token for unattended private-repo pushes (ADR-0019) ──────
        # OFF for now. Wiring is best-effort: a missing/unreadable token file is
        # a non-fatal skip (slop launches without push auth + a stderr note), so
        # you can enable the line below BEFORE the secret exists and nothing
        # breaks — the first launch after a readable token appears picks it up.
        #
        # To turn it on later, pick ONE provisioning method, then uncomment:
        #   githubTokenFile = "/run/agenix/gh-token";
        #
        # (a) Easiest — a user-owned plaintext file (the launcher cats it as YOU,
        #     before entering the jail, so it must be readable by your user):
        #       install -m 600 /dev/stdin ~/.config/slop/gh-token <<<'github_pat_...'
        #       githubTokenFile = "/home/you/.config/slop/gh-token";
        # (b) Recommended — agenix/sops secret with owner = your user, decrypted
        #     to /run/agenix/gh-token (mode 0400). Then githubTokenFile points there.
        #
        # SECURITY: with openEgress the token is reachable by anything in the
        # jail. Use a FINE-GRAINED PAT scoped only to the repos the agent should
        # push to (Contents: read/write), short expiry. NEVER commit the token or
        # put it in the project tree — only the runtime PATH is referenced here.
      };

      slopCmd = slop.mkSlop {
        claudeBin = bins.agent;
        jailShellBin = bins.jail-shell;
        accountNames = builtins.attrNames accounts;
      };
    in
    {
      # `nix run .#slop -- work` from any project directory (no NixOS module
      # needed, but you still need the sandbox prerequisites: on NixOS enable
      # security.sandboxed; elsewhere run nix-slop-dev#setup-linux).
      packages.${system} = {
        slop = slopCmd;
        default = slopCmd;
      };

      # Recommended NixOS integration — add to your system flake instead:
      #
      #   imports = [
      #     nix-slop-dev.nixosModules.sandboxed
      #     nix-slop-dev.nixosModules.slop
      #   ];
      #   security.sandboxed = { enable = true; users = [ "you" ]; };
      #   programs.slop = {
      #     enable = true;
      #     accounts = { personal.type = "oauth"; work.type = "oauth"; };
      #     defaultAccount = null;   # always explicit
      #     # openEgress = true; nixInJail = true;        # module defaults
      #     # shareIdentityFile = true;                   # module default (OAuth once)
      #     # githubTokenFile = "/run/agenix/gh-token";   # push to private repos;
      #     #   best-effort — safe to set before the secret exists (see mkBins
      #     #   block above for provisioning). Leave unset until you're ready.
      #   };
      #
      # Then, from any project directory:
      #   slop personal              # jailed claude as personal
      #   slop work                  # jailed claude as work
      #   slop --shell work          # restricted, network-confined shell (secret work)
      #
      # SECURITY POSTURE: with openEgress the agent reaches ANY host, so the
      # filesystem Jail is the only barrier. Keep secrets OUT of the project
      # tree, git, the Exchange, and Scratch (the always-in-context
      # secret-handling rule tells the agent the same). Use `slop --shell` for
      # anything involving live secrets.
    };
}
