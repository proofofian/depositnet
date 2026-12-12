#!/bin/bash
# Stop and clean the local network, destroy the depositnet local L1 node
# cluster, delete the depositnet config, and confirm that no avalanchego
# process, 9650-9669 listener or cluster folder is left.
source "$(dirname "$0")/common.sh"
CLUSTER="$CHAIN-local-node-local-network"
CLUSTER_DIR="$HOME/.avalanche-cli/local/$CLUSTER"
run down-stop avalanche network stop --skip-update-check || die "network stop failed"
# The L1's validator node is a separate local cluster that network stop/clean
# and blockchain delete leave behind; without this the next deploy prompts.
if [ -e "$CLUSTER_DIR" ]; then
  run down-destroy avalanche node local destroy "$CLUSTER" --skip-update-check || die "node local destroy failed"
fi
run down-clean avalanche network clean --skip-update-check || die "network clean failed"
if avalanche blockchain list --skip-update-check 2>/dev/null | grep -qw "$CHAIN"; then
  run down-delete avalanche blockchain delete "$CHAIN" --skip-update-check || die "blockchain delete failed"
fi
sleep 2
left=$(pgrep -x avalanchego || true); [ -z "$left" ] || die "avalanchego still running: $left"
ports=$(ss -ltn 2>/dev/null | awk '{print $4}' | grep -E ':96(5[0-9]|6[0-9])$' || true)
[ -z "$ports" ] || die "still listening: $ports"
[ ! -e "$CLUSTER_DIR" ] || die "cluster folder still present: $CLUSTER_DIR"
echo "down: no avalanchego process, no listener on 9650-9669, no $CLUSTER folder, $CHAIN config deleted"
