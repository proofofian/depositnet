#!/bin/bash
# Shared settings for depositnet scripts. Source it; do not run it.
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CHAIN=depositnet
CHAIN_ID=77001
GENESIS="$ROOT/genesis/depositnet.json"
DEMO_DIR="$ROOT/contracts/treasury-deposit-tokens"
ONBOARDING_DIR="$ROOT/onboarding"
LOGDIR=${DEPOSITNET_LOGDIR:-$HOME/scratch/depositnet}
# Written by up.sh after it deploys MemberOnboarding.
ONBOARDING_ADDR_FILE="$LOGDIR/onboarding-address.txt"
# Anvil's default test mnemonic (public test keys, local chains only), kept in a
# mode-600 file outside the repo and recreated from Anvil itself when missing.
MNEMONIC_FILE=${DEPOSITNET_MNEMONIC_FILE:-$HOME/.config/depositnet/anvil-default.mnemonic}
# Validator-manager owner: the address avalanche-cli funds and signs with on local networks.
VM_OWNER=0x8db97C7cEcE249c2b98bDC0226Cc4C2A57BF52FC
TX_ALLOWLIST=0x0200000000000000000000000000000000000002
DEPLOYER_ALLOWLIST=0x0200000000000000000000000000000000000000
export PATH="$HOME/.foundry/bin:$HOME/.local/bin:$PATH"
mkdir -p "$LOGDIR"

# Demo roles = Anvil mnemonic indexes 0-9 (as in script/Demo.s.sol); outsider = 10;
# onboarding officers = 11 and 12; BANK_C (a bank waiting to join) = 13.
ROLES=(CENTRAL_BANK BANK_A BANK_B OPERATOR ACME_ADMIN MAKER CHECKER SUPPLIER_A SUPPLIER_B ACME_RESERVE OUTSIDER OFFICER_1 OFFICER_2 BANK_C)
idx(){ local i; for i in "${!ROLES[@]}"; do [ "${ROLES[$i]}" = "$1" ] && { echo "$i"; return; }; done; return 1; }

# Every avalanche/forge/cast output goes to a log; only filtered lines are shown.
filt(){ grep -viE 'private|key|mnemonic|ewoq|deployer' | sed -E 's/[0-9a-fA-F]{64}/<hex64>/g'; }
tidy(){ sed 's/\x1b\[[0-9;?]*[A-Za-z]//g; s/\r/\n/g' | grep -v '^\s*$' | grep -vE '\.\.\. +[0-9]+% \['; }
run(){ local n=$1; shift; "$@" < /dev/null > "$LOGDIR/$n.log" 2>&1; local rc=$?; echo "[$n rc=$rc]"; filt < "$LOGDIR/$n.log" | tidy; return $rc; }
die(){ echo "ERROR: $*" >&2; exit 1; }

ensure_mnemonic(){
  [ -s "$MNEMONIC_FILE" ] && return 0
  ( umask 077; mkdir -p "$(dirname "$MNEMONIC_FILE")"
    local t; t=$(mktemp)
    timeout 5 anvil --port 18545 > "$t" 2>&1
    sed -n 's/^Mnemonic:[[:space:]]*//p' "$t" | head -1 > "$MNEMONIC_FILE"; rm -f "$t" )
  [ "$(wc -w < "$MNEMONIC_FILE")" = 12 ] || die "could not recreate the Anvil test mnemonic file"
}
addr(){ cast wallet address --mnemonic "$MNEMONIC_FILE" --mnemonic-index "$(idx "$1")" 2>/dev/null; }
signer(){ echo --mnemonic "$MNEMONIC_FILE" --mnemonic-index "$(idx "$1")"; }
rpc_url(){ avalanche blockchain describe "$CHAIN" --skip-update-check 2>/dev/null \
  | grep -oE 'http://127\.0\.0\.1:[0-9]+/ext/bc/[A-Za-z0-9]+/rpc' | head -1; }
