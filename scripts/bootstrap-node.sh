#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 PersonifAI LLC
# Metis - Remote Node Bootstrap Script
#
# Joins this machine to a Metis cluster's Tailscale overlay network so the
# controller (possibly on a different physical network) can reach it and
# provision it with `pai cluster add-node`.
#
# The cluster operator mints a single-use join key with
# `pai cluster mint-join-key`, which prints the exact one-liner to run here:
#
#   curl -fsSL <script-url> | sudo bash -s -- \
#       --auth-key tskey-auth-XXXX \
#       [--ssh-pubkey "ssh-ed25519 AAAA... operator@controller"] \
#       [--ssh-user <user>]
#
# What it does:
#   1. Installs Tailscale (official installer) if not present
#   2. Joins the operator's tailnet with the provided auth key
#      (ACL tags ride in with the key — access is restricted from first packet)
#   3. Optionally authorizes the controller's SSH public key so Ansible
#      provisioning works without password auth
#   4. Prints this node's overlay IP to send back to the operator

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# Unified one-paste mode (fu 50, 2026-08-18): TOKEN + PAI_URL make this
# script CHAIN into bootstrap enrollment after the tailnet join — one paste
# at the node does network + birth. In that mode the script runs AS THE
# USER (enrollment owns ~/.ssh and prompts sudo itself); the legacy
# `| sudo bash` join-only invocation still works unchanged.
AUTH_KEY="${AUTH_KEY:-}"
TOKEN="${TOKEN:-}"
PAI_URL="${PAI_URL:-}"
SSH_PUBKEY=""
SSH_USER="${SUDO_USER:-}"

usage() {
    echo "Usage: sudo bash bootstrap-node.sh --auth-key tskey-auth-XXXX [--ssh-pubkey \"<key>\"] [--ssh-user <user>]"
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        # ${2:?...} → clear error instead of "unbound variable" when a
        # line-wrapped paste separates a flag from its value
        --auth-key)   AUTH_KEY="${2:?--auth-key needs a value — was the command line-wrapped when pasted?}"; shift 2 ;;
        --ssh-pubkey) SSH_PUBKEY="${2:?--ssh-pubkey needs a value — was the command line-wrapped when pasted?}"; shift 2 ;;
        --ssh-user)   SSH_USER="${2:?--ssh-user needs a value — was the command line-wrapped when pasted?}"; shift 2 ;;
        --token)      TOKEN="${2:?--token needs a value}"; shift 2 ;;
        --pai-url)    PAI_URL="${2:?--pai-url needs a value}"; shift 2 ;;
        -h|--help)    usage ;;
        tskey-*)      AUTH_KEY="$1"; shift ;;
        *)            echo -e "${RED}Unknown argument: $1${NC}"; usage ;;
    esac
done

if [ -n "$TOKEN" ]; then
    # Unified mode: must run as the human user — enrollment installs into
    # THEIR ~/.ssh and its own sudo prompts handle the root parts.
    if [ "$EUID" -eq 0 ]; then
        echo -e "${RED}ERROR: unified mode (TOKEN set) runs as your user, not root —${NC}"
        echo -e "${RED}       drop the sudo; the script asks for it where needed${NC}"
        exit 1
    fi
    SUDO="sudo"
elif [ "$EUID" -ne 0 ]; then
    echo -e "${RED}ERROR: This script must run as root (use sudo)${NC}"
    exit 1
else
    SUDO=""
fi

if [ -z "$AUTH_KEY" ]; then
    echo -e "${RED}ERROR: --auth-key is required (ask your cluster operator for one)${NC}"
    usage
fi

echo -e "${CYAN}========================================"
echo "Metis - Remote Node Bootstrap"
echo -e "========================================${NC}"
echo ""

# --- Step 1: Install Tailscale ---
if command -v tailscale >/dev/null 2>&1; then
    echo -e "${GREEN}✓ Tailscale already installed:${NC} $(tailscale version | head -1)"
else
    echo -e "${CYAN}Installing Tailscale...${NC}"
    curl -fsSL https://tailscale.com/install.sh | sh
    echo -e "${GREEN}✓ Tailscale installed${NC}"
fi

# --- Step 2: Join the tailnet ---
echo -e "${CYAN}Joining the cluster overlay network...${NC}"
$SUDO tailscale up --auth-key="$AUTH_KEY"

TS_IP="$(tailscale ip -4 | head -1)"
if [ -z "$TS_IP" ]; then
    echo -e "${RED}ERROR: Joined tailnet but could not determine overlay IP${NC}"
    exit 1
fi
TS_NAME="$(tailscale status --json 2>/dev/null \
    | grep -o '"DNSName": *"[^"]*"' | head -1 | cut -d'"' -f4 | sed 's/\.$//')"
echo -e "${GREEN}✓ Joined overlay network — this node is ${TS_IP}${TS_NAME:+ (${TS_NAME})}${NC}"

# --- Step 3: Authorize controller SSH key (for Ansible provisioning) ---
if [ -n "$SSH_PUBKEY" ]; then
    if [ -z "$SSH_USER" ]; then
        echo -e "${YELLOW}WARNING: --ssh-pubkey given but no --ssh-user and \$SUDO_USER is empty; skipping SSH key install${NC}"
    else
        USER_HOME="$(getent passwd "$SSH_USER" | cut -d: -f6)"
        if [ -z "$USER_HOME" ] || [ ! -d "$USER_HOME" ]; then
            echo -e "${RED}ERROR: Cannot resolve home directory for user '$SSH_USER'${NC}"
            exit 1
        fi
        mkdir -p "$USER_HOME/.ssh"
        touch "$USER_HOME/.ssh/authorized_keys"
        if grep -qF "$SSH_PUBKEY" "$USER_HOME/.ssh/authorized_keys"; then
            echo -e "${GREEN}✓ Controller SSH key already authorized for ${SSH_USER}${NC}"
        else
            echo "$SSH_PUBKEY" >> "$USER_HOME/.ssh/authorized_keys"
            echo -e "${GREEN}✓ Controller SSH key authorized for ${SSH_USER}${NC}"
        fi
        chmod 700 "$USER_HOME/.ssh"
        chmod 600 "$USER_HOME/.ssh/authorized_keys"
        chown -R "$SSH_USER:$(id -gn "$SSH_USER")" "$USER_HOME/.ssh"
    fi
fi

# --- Unified mode: chain straight into enrollment (fu 50) ---
if [ -n "$TOKEN" ]; then
    if [ -z "$PAI_URL" ]; then
        echo -e "${RED}ERROR: TOKEN set but PAI_URL empty — cannot chain into enrollment${NC}"
        exit 1
    fi
    echo ""
    echo -e "${CYAN}Overlay joined (${TS_IP}) — chaining into node enrollment...${NC}"
    ENROLL_CURL="-fsS"; [ "${PAI_BOOTSTRAP_INSECURE:-0}" = "1" ] && ENROLL_CURL="-fsSk"
    # A freshly-joined node can race tailnet DNS/routing for a moment.
    for _try in 1 2 3 4 5; do
        curl $ENROLL_CURL --connect-timeout 5 "$PAI_URL/bootstrap" -o /tmp/pai-enroll.$$ && break
        echo "  controller not reachable yet (attempt $_try/5) — retrying in 3s"
        sleep 3
    done
    [ -s /tmp/pai-enroll.$$ ] || { echo -e "${RED}ERROR: could not fetch $PAI_URL/bootstrap over the new tailnet link${NC}"; exit 1; }
    TOKEN="$TOKEN" PAI_URL="$PAI_URL" PAI_BOOTSTRAP_INSECURE="${PAI_BOOTSTRAP_INSECURE:-0}"         sh /tmp/pai-enroll.$$
    rc=$?
    rm -f /tmp/pai-enroll.$$
    exit $rc
fi

# --- Summary (join-only / legacy mode) ---
echo ""
echo -e "${CYAN}========================================"
echo "Bootstrap complete"
echo -e "========================================${NC}"
echo ""
echo -e "Overlay IP: ${GREEN}${TS_IP}${NC}"
echo ""
echo "Send this IP back to your cluster operator. They will finish"
echo "provisioning from the controller with:"
echo ""
echo -e "  ${CYAN}pai cluster add-node ${TS_IP} -u ${SSH_USER:-<your-username>}${NC}"
echo ""
