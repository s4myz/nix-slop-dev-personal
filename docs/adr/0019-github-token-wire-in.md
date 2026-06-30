# Wire a GitHub token into the jail for unattended private-repo pushes

The jail binds the project CWD, the per-Account state, and shared caches —
**not** `~/.config/gh`, `~/.ssh`, or any host git credential (ADR-0004,
ADR-0016). So the agent can read and commit, but `git push` / `git fetch`
against a private GitHub remote fails: there is no credential reachable inside
the jail, and `env -i` drops anything the host shell had. For interactive use
that is fine — the human pushes from the host. For **long-running, unattended
desktop instances** (e.g. an agent left working on a branch overnight) there is
no human to push, so the agent needs its own credential.

## Decision

- Add an opt-in `githubTokenFile` arg to `mkBins`/`mkShell` (default `null`) and
  a matching `programs.slop.githubTokenFile` option. It is a runtime-readable
  **path** to a GitHub token (e.g. `/run/agenix/gh-token`); the path is baked
  into the launcher, the secret never enters the store.
- At launch the preamble reads the file, exports `GH_TOKEN` + `GITHUB_TOKEN`
  into the launch subshell only, and sets `SLOP_GH_TOKEN_FWD="-e GH_TOKEN -e
  GITHUB_TOKEN"` so the caller adds those forwards to `sandboxed`. This mirrors
  the existing apikey-`keyFile` / `ANTHROPIC_API_KEY` plumbing (ADR-0014); the
  token never escapes the subshell and never lands in the store.
- The jail combinator list (`githubTokenForward`, gated on the token being
  configured) `try-fwd-env`s `GH_TOKEN`/`GITHUB_TOKEN` through `env -i` and sets
  a github.com git credential helper via git's `GIT_CONFIG_*` env:
  `credential.https://github.com.helper = !gh auth git-credential`. `gh auth
  git-credential` reads `GH_TOKEN` directly (no `gh` login / `hosts.yml`
  needed), so both `gh` and bare `git` over HTTPS authenticate. Using gh's
  helper (rather than an inline `$GH_TOKEN` helper) keeps the value free of `$`,
  which the jail launcher's shellcheck rejects, and writes nothing to a
  jail-ephemeral `~/.gitconfig`.
- The restricted `jail-shell` is network-confined (ADR-0016), so a token there
  cannot reach GitHub anyway; the forward rides the same launcher but only the
  open-egress agent can use it.

## Considered Options

- **Inline credential helper** `!f() { ...printf ...$GH_TOKEN; }; f`. Rejected:
  the `$GH_TOKEN`/`$1` inside the jail launch script trip shellcheck (SC2016)
  and fail the jail derivation build. `gh auth git-credential` is equivalent,
  canonical, and `$`-free.
- **Bind `~/.config/gh` read-only** so host `gh auth login` just works.
  Rejected as the default: it exposes the full host gh token (typically a broad
  classic OAuth scope) to an open-egress agent. A narrowly-scoped PAT via
  `githubTokenFile` is the safer primitive; a bind can be added later via
  `extraCombinators` for users who want it.
- **SSH remotes + agent forwarding.** Rejected: `~/.ssh` is deliberately
  unbound, and forwarding an agent socket into an open-egress jail is a broader
  grant than a single-scope HTTPS token.

## Consequences

- Default (`githubTokenFile = null`) emits a byte-identical launcher and
  combinator list — verified against the pre-change drv baselines.
- With `openEgress = true` the token is reachable (and exfiltratable) by
  anything in the jail, same surface as the OAuth token (ADR-0016). Prefer a
  fine-grained PAT scoped to the repos the agent needs, with a short expiry.
  Genuine secret work still belongs in the network-confined `jail-shell`.
- The token path is baked but the value is read at each launch, so rotating the
  file (agenix rekey, PAT refresh) needs no rebuild.
