# End-to-end functional test for the personal posture (ADR-0016/0017/0018):
# open egress, live nix-in-jail, and the global per-$PWD + per-Account launcher.
# Boots a real NixOS guest under KVM (functional layer, x86_64-linux only,
# ADR-0006). Companion to the eval/contract checks (open-egress-launcher,
# nix-in-jail-combinators, account-placeholder-allowed, global-launcher-*),
# which pin the launcher TEXT; this proves the runtime behaviour.
#
# Proven here:
#   A. open egress  — `sandboxed --open-egress` reaches a non-allowlisted host
#      while plain `sandboxed` still blocks it (and auditd records the block).
#   B. live nix     — inside the nixInJail jail the daemon socket is bound, the
#      whole /nix/store is visible, and `nix store ping` reaches the daemon.
#   C. isolation    — the global launcher's dual placeholder resolution yields
#      per-Account AND per-directory ($PWD) isolated credential/session roots,
#      with no cross-leak.
{
  pkgs,
  self,
}:
let
  slop-oracle = pkgs.writeShellScriptBin "slop-oracle" (builtins.readFile ./oracle/slop-oracle.sh);
  stubToken = "SLOP_OK";

  # The personal posture: open egress + live nix + two OAuth Accounts, no
  # default (always explicit). Placeholder projectName (omitted) => the global
  # launcher path with per-$PWD isolation.
  bins = (self.lib.slopEnv pkgs).mkBins {
    accounts = {
      personal = {
        type = "oauth";
      };
      work = {
        type = "oauth";
      };
    };
    defaultAccount = null;
    openEgress = true;
    nixInJail = true;
  };
in
pkgs.testers.runNixOSTest {
  name = "slop-personal-functional";

  nodes.server =
    { ... }:
    {
      services.nginx = {
        enable = true;
        virtualHosts."stub" = {
          default = true;
          locations."/".return = "200 ${stubToken}";
        };
      };
      networking.firewall.allowedTCPPorts = [ 80 ];
    };

  nodes.agent =
    { ... }:
    {
      imports = [ self.nixosModules.sandboxed ];

      security.sandboxed = {
        enable = true;
        users = [ "agent" ];
      };

      # Live nix-in-jail needs nix-command reachable from the in-jail nix.conf
      # (deep-bound /etc/nix). flakes is harmless and matches the host posture.
      nix.settings.experimental-features = [
        "nix-command"
        "flakes"
      ];

      users.users.agent.isNormalUser = true;

      # Only the raw nixInJail jailedShell is realised (no agent package, like
      # account-functional). curl + oracle back the egress probes; gnused
      # materialises the per-(proj,acct) launchers the way the wrapper does.
      environment.systemPackages = [
        bins.jailedShell
        slop-oracle
        pkgs.curl
        pkgs.gnused
      ];
    };

  testScript = ''
    start_all()
    server.wait_for_unit("nginx.service")
    agent.wait_for_unit("multi-user.target")
    agent.wait_for_unit("auditd.service")
    agent.wait_for_unit("nix-daemon.socket")

    server_ip = server.succeed(
        "ip -4 -o addr show scope global | awk '{print $4}' | cut -d/ -f1"
        " | grep 192.168 | head -1"
    ).strip()
    url = f"http://{server_ip}/"

    # Sanity: stub reachable unconfined (anchors the boundary assertions).
    agent.succeed(f"curl --fail --silent --max-time 5 {url} | grep -q ${stubToken}")

    # ── A. open egress ───────────────────────────────────────────────────
    # --open-egress reaches a NON-allowlisted host (no -a). Default sandboxed
    # still blocks it, and the block is recorded by auditd.
    agent.succeed(
        f"su - agent -c 'sandboxed -q --open-egress -- slop-oracle net-allow {url}'"
    )
    agent.succeed(
        f"su - agent -c 'sandboxed -q -- slop-oracle net-deny {url}'"
    )
    agent.succeed(
        f"su - agent -c 'SLOP_LOG_CMD=\"sandboxed --log\" slop-oracle violation-logged {server_ip}'"
    )

    # ── helpers for the jail proofs ──────────────────────────────────────
    state = "/home/agent/.local/state/claude"

    # Materialise a per-(project,account) jailed-shell exactly as the global
    # launcher does: two slash-anchored seds (projectName then account).
    def materialise(proj, acct):
        agent.succeed(
            f"su - agent -c 'sed"
            f" -e \"s|/projects/__SLOP_ENV_PROJECT_NAME__|/projects/{proj}|g\""
            f" -e \"s|/__SLOP_ENV_ACCOUNT__|/{acct}|g\""
            f" ${bins.jailedShell}/bin/jailed-shell > /home/agent/j-{proj}-{acct}"
            f" && chmod +x /home/agent/j-{proj}-{acct}'"
        )

    # Bootstrap the host state the binds require (per account-functional).
    def bootstrap(proj, acct):
        cfg = f"{state}/projects/{proj}/{acct}"
        agent.succeed(
            f"su - agent -c 'mkdir -p {state}/accounts/{acct} {cfg}/sessions /home/agent/{proj}"
            f" && touch {state}/accounts/{acct}/.credentials.json'"
        )

    def run_in(proj, acct, script):
        cfg = f"{state}/projects/{proj}/{acct}"
        return (
            f"su - agent -c 'cd /home/agent/{proj} && CLAUDE_CONFIG_DIR={cfg}"
            f" /home/agent/j-{proj}-{acct} -c \"{script}\"'"
        )

    for proj, acct in [("projx", "personal"), ("projx", "work"), ("projy", "personal")]:
        bootstrap(proj, acct)
        materialise(proj, acct)

    # ── B. live nix-in-jail ──────────────────────────────────────────────
    # The daemon socket is bound, the whole store is visible (not just the
    # closure), and the in-jail nix client reaches the daemon over the socket.
    agent.succeed(run_in("projx", "personal", "test -S /nix/var/nix/daemon-socket/socket"))
    store_n = agent.succeed(run_in("projx", "personal", "ls /nix/store | wc -l")).strip()
    assert int(store_n) > 100, f"in-jail /nix/store looks like a closure, not the whole store: {store_n}"
    agent.succeed(run_in("projx", "personal", "nix store ping"))

    # ── C. per-Account AND per-directory isolation ───────────────────────
    # personal@projx writes a token + session marker from inside its jail.
    agent.succeed(run_in("projx", "personal",
        "echo PTOKEN > \\\"\\$CLAUDE_CONFIG_DIR/.credentials.json\\\""
        " && echo HI > \\\"\\$CLAUDE_CONFIG_DIR/sessions/marker\\\""))
    # Credential isolation: lands in accounts/personal, not accounts/work.
    agent.succeed(f"grep -q PTOKEN {state}/accounts/personal/.credentials.json")
    agent.fail(f"grep -q PTOKEN {state}/accounts/work/.credentials.json")
    # Per Account-and-project session isolation: projx/personal, not projx/work.
    agent.succeed(f"test -f {state}/projects/projx/personal/sessions/marker")
    agent.fail(f"test -f {state}/projects/projx/work/sessions/marker")

    # work@projx writes its own token: distinct store, no clobber of personal.
    agent.succeed(run_in("projx", "work",
        "echo WTOKEN > \\\"\\$CLAUDE_CONFIG_DIR/.credentials.json\\\""))
    agent.succeed(f"grep -q WTOKEN {state}/accounts/work/.credentials.json")
    agent.fail(f"grep -q WTOKEN {state}/accounts/personal/.credentials.json")

    # Per-directory isolation: personal@projy is a distinct session root from
    # personal@projx (the global launcher derives projectName from $PWD).
    agent.succeed(run_in("projy", "personal",
        "echo HI2 > \\\"\\$CLAUDE_CONFIG_DIR/sessions/marker\\\""))
    agent.succeed(f"test -f {state}/projects/projy/personal/sessions/marker")
    agent.fail(f"test -f {state}/projects/projx/personal/sessions/marker2")
  '';
}
