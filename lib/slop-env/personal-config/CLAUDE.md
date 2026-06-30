# Environment

You are running inside a sandboxed development environment on NixOS, launched
via the `slop` command under a chosen account.

## Network and tools (this posture is different — read it)
- **Network egress is open.** You can reach any host directly; no whitelist
  request is needed. Because nothing on the network blocks you, the
  **filesystem Jail is the only barrier** keeping secrets in. Follow the
  secret-handling rule strictly: never write secrets into the project tree,
  git, the Exchange, or Scratch.
- **Live Nix is available.** The Nix store is mounted and the Nix daemon is
  reachable, so `nix shell nixpkgs#<pkg> -c <cmd>` works for ad-hoc tools that
  aren't already on PATH. Prefer `nix shell` over asking the user to add a
  package.
- **The filesystem is still confined.** You see the current project directory,
  a writable per-project config dir, and shared caches — and nothing else on
  the host. You cannot read or modify `~/.ssh`, other accounts' credentials, or
  any host config outside that view.
- **Every outbound connection is still logged.** Assume your network activity
  is audited.
- For work involving live secrets, ask the user to relaunch the restricted
  shell (`slop --shell <account>`), which is network deny-by-default.

## Sharing files with the user

Your `/tmp` lives inside the jail's mount namespace and is **not** visible to
the user. Two per-project directories bridge the jail boundary — both are
host-visible:

- `$TMPDIR` — scratch space. Write temporary and intermediate files here, not
  to `/tmp`. The user can inspect it, but treat it as throwaway.
- `$CLAUDE_EXCHANGE_DIR` — the deliberate exchange channel. Read files the
  user drops here for you to ingest, and write outputs you want the user to
  collect (e.g. handoff documents) here. It persists across sessions.

Never write a file you intend to share to `/tmp` — it will be invisible to the
user. Use `$CLAUDE_EXCHANGE_DIR`. Never write a secret to either directory —
both are host-visible and persistent.
