#!/bin/bash
# deenroll-node-local — LOGICAL wipe: return this node to "never met the
# fleet", without reflashing (onboarding test plan, Test 1; doubles as the
# uninstall story). Run ON the node, as the human, with sudo:
#
#     sudo bash deenroll-node-local.sh [--keep-tailscale]
#
# Removes everything PAI installed; leaves the operating system (docker,
# packages) alone — prep is idempotent and a real user's machine has
# arbitrary priors anyway. THE CONTROLLER-SIDE half (tailscale admin device
# delete, cluster DB row, inventory line) is separate and listed at the end.
#
# CI GUARD: pop-os hosts the GitHub Actions runners. This script refuses to
# touch /opt/actions-runner*, the pai-ci account, or the buildx builder —
# they are CI infrastructure, not fleet enrollment state.
set -eu
[ "$(id -u)" = 0 ] || { echo "run with sudo" >&2; exit 1; }
KEEP_TS=0; [ "${1:-}" = "--keep-tailscale" ] && KEEP_TS=1
say() { printf 'deenroll: %s\n' "$*"; }

# ── agent + containers ─────────────────────────────────────────────────────
systemctl disable --now pai-node-agent 2>/dev/null && say "agent stopped+disabled" || true
rm -f /etc/systemd/system/pai-node-agent.service /etc/pai-node-agent.env \
      /etc/pai-node-agent.env.container-backup /usr/local/bin/pai-node-agent
systemctl disable --now pai-hostd 2>/dev/null || true
rm -f /usr/local/bin/pai-hostd /etc/systemd/system/pai-hostd.service
systemctl daemon-reload
docker ps -a --format '{{.Names}}' 2>/dev/null | grep -E '^pai-' | xargs -r docker rm -f 2>/dev/null || true
say "agent, hostd, pai-* containers removed"

# ── the gate + grants ──────────────────────────────────────────────────────
rm -f /usr/local/bin/pai-gate /usr/local/bin/pai-apply
rm -f /etc/sudoers.d/pai-cluster /etc/sudoers.d/pai-node-maintenance /etc/sudoers.d/pai-apply
say "gate + sudoers grants removed"

# ── trust + state ──────────────────────────────────────────────────────────
rm -rf /etc/pai /var/lib/pai-node-agent
say "/etc/pai (PKI, marker) + agent state removed"

# ── the pinned controller key ──────────────────────────────────────────────
U="${SUDO_USER:-}"
if [ -n "$U" ]; then
    AK="$(getent passwd "$U" | cut -d: -f6)/.ssh/authorized_keys"
    if [ -f "$AK" ]; then
        # Only lines that are OURS: the pai-gate pin, or a bare key whose
        # comment names the controller accounts. The human's other keys stay.
        TMP="$(mktemp)"
        grep -vE 'command="/usr/local/bin/pai-gate"|pai-assistant@|rbpai@AWOLF|ServerFleet' "$AK" > "$TMP" || true
        chown "$U:$(id -gn "$U")" "$TMP" && chmod 600 "$TMP" && mv "$TMP" "$AK"
        say "controller key(s) removed from $U's authorized_keys"
    fi
fi

# ── service account ────────────────────────────────────────────────────────
# NEVER touch pai-ci (CI) — only the fleet's agent account.
id -u pai-agent >/dev/null 2>&1 && userdel pai-agent 2>/dev/null && say "pai-agent account removed" || true

# ── data (asked, not assumed) ──────────────────────────────────────────────
if [ -d /data/pai ]; then
    say "NOTE: /data/pai left in place (models/caches — delete manually if a"
    say "      truly cold node is wanted: rm -rf /data/pai)"
fi

# ── tailnet ────────────────────────────────────────────────────────────────
if [ "$KEEP_TS" = 0 ] && command -v tailscale >/dev/null 2>&1; then
    tailscale logout 2>/dev/null && say "tailscale logged out" || true
else
    say "tailscale left connected (--keep-tailscale)"
fi

say "done — this machine no longer knows the fleet."
say ""
say "CONTROLLER-SIDE half (run there / in its admin):"
say "  1. tailscale admin: delete this device (frees the name + IP)"
say "  2. remove this node's line from ansible/inventory/hosts"
say "  3. pai cluster: remove the node row so registration is first-contact"
say "  4. pki/nodes/<name>/ on the controller: delete so certs re-issue fresh"
