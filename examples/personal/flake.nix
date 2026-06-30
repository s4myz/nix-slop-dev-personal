{
  description = "Personal multi-account jailed Claude Code (open egress + live nix)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    # Point this at YOUR fork of nix-slop-dev.
    nix-slop-dev.url = "github:pete3n/nix-slop-dev";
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
        # Wire a GitHub token in so the agent can push to private repos in
        # long-running/unattended sessions (ADR-0019). Point at a runtime-
        # readable path; the path is baked, never the secret. Uncomment + set:
        #   githubTokenFile = "/run/agenix/gh-token";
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
      #     # githubTokenFile = "/run/agenix/gh-token";   # push to private repos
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
