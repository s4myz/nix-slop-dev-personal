# Secret handling

Universal secret-hygiene rules, always in context. They hold no matter how the
network is configured — treat them as load-bearing, not advisory.

## Never persist a secret where it can leak
Do not write secrets, tokens, API keys, credentials, private keys, or PII into:
- the project working tree (it is your read-write CWD),
- git — never `git add`, `git commit`, or `git stash` a secret,
- `$CLAUDE_EXCHANGE_DIR` or `$TMPDIR` — both are host-visible and persist
  across sessions,
- any file you create that outlives the task.

If you must hold a secret in memory to use it, use it and move on. Do not echo
it, log it, or paste it into a file.

## Reading is fine; copying is the risk
You may read a config that contains a secret if the task needs it. Do not copy
that secret somewhere more exposed than where you found it.

## Redact in handoffs and summaries
When writing a handoff, summary, plan, or any shared document, redact secrets
and PII — use placeholders (`sk-ant-…`, `<token>`, `/run/agenix/<secret>`),
never the real value.

## Real secret work belongs in the restricted shell
If a task genuinely needs you to generate, rotate, or test a live secret, stop
and ask the user to relaunch the restricted **jail-shell** (network
deny-by-default). When they do, use the **handoff** skill to brief the next
session on what to do.

## When unsure, ask
If you can't tell whether a value is sensitive, treat it as sensitive and ask
before writing it anywhere.
