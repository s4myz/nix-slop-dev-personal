# Contract check for the `sandboxed --open-egress` flag (ADR-0016).
#
# Greps the built `sandboxed` wrapper script to prove:
#   1. the --open-egress flag is parsed,
#   2. the IP egress filter (IPAddressDeny=any + the loopback allows) is no
#      longer hardcoded as unconditional systemd-run argv — it is gated behind
#      `open_egress`,
#   3. auditd connect logging (the -a always,exit ... -S connect rule) is left
#      intact, so `sandboxed --log` still records under open egress.
{
  pkgs,
  sandboxed,
}:
pkgs.runCommand "sandboxed-open-egress" { } ''
  script="${sandboxed}/bin/sandboxed"

  # 1. The flag is parsed.
  if ! grep -q -- '--open-egress)' "$script"; then
    echo "FAIL: no --open-egress arm in the arg parser" >&2
    exit 1
  fi

  # 2. The IP filter is gated, not unconditional. The old form emitted
  #    `--property="IPAddressDeny=any"` (inner double quotes) as a literal
  #    systemd-run argv line; after gating it only appears inside the
  #    conditionally-built egress_props string (no inner quotes).
  if grep -q -- '--property="IPAddressDeny=any"' "$script"; then
    echo "FAIL: IPAddressDeny=any is still hardcoded in the systemd-run argv" >&2
    exit 1
  fi
  if ! grep -q 'if \[ "$open_egress" -eq 0 \]' "$script"; then
    echo "FAIL: no open_egress gate found" >&2
    exit 1
  fi
  if ! grep -q 'egress_props=.*IPAddressDeny=any' "$script"; then
    echo "FAIL: gated egress_props does not carry the default deny policy" >&2
    exit 1
  fi

  # 3. auditd connect logging survives (unchanged) so --log still works.
  if ! grep -q 'always,exit' "$script"; then
    echo "FAIL: auditd connect rule appears to have been removed" >&2
    exit 1
  fi

  echo "ok: --open-egress parsed; IP filter gated; auditd logging intact" > $out
''
