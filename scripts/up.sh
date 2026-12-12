#!/bin/bash
# Create depositnet from genesis/depositnet.json, deploy it to a local network,
# and run the treasury-deposit-tokens demo on it. Stops on the first error.
source "$(dirname "$0")/common.sh"
avalanche blockchain list --skip-update-check 2>/dev/null | grep -qw "$CHAIN" && die "$CHAIN config exists; run scripts/down.sh first"
[ -f "$DEMO_DIR/script/Demo.s.sol" ] || die "submodule missing; run: git submodule update --init --recursive"
ensure_mnemonic

run up-create avalanche blockchain create "$CHAIN" --genesis "$GENESIS" --evm --evm-token DEP --latest \
  --sovereign=true --proof-of-authority --icm=false \
  --validator-manager-owner "$VM_OWNER" --proxy-contract-owner "$VM_OWNER" --skip-update-check || die "create failed"

timeout 900 avalanche blockchain deploy "$CHAIN" --local --skip-update-check < /dev/null > "$LOGDIR/up-deploy.log" 2>&1
rc=$?; echo "[up-deploy rc=$rc]"
filt < "$LOGDIR/up-deploy.log" | tidy | grep -E 'RPC Endpoint|ChainID|VM Version|Validation|successfully|ERROR|rror' | sort -u
[ $rc = 0 ] || die "deploy failed"

RPC=$(rpc_url); [ -n "$RPC" ] || die "no RPC URL found"
echo "$RPC" > "$LOGDIR/rpc.txt"; echo "RPC: $RPC"
got=$(cast chain-id --rpc-url "$RPC" 2>&1) || die "chain-id query failed"
[ "$got" = "$CHAIN_ID" ] || die "chain id $got, expected $CHAIN_ID"

W=(); for i in 0 1 2 3 4 5 6 7 8 9; do W+=(--mnemonics "$MNEMONIC_FILE" --mnemonic-indexes "$i"); done
cd "$DEMO_DIR"
run up-demo forge script script/Demo.s.sol --rpc-url "$RPC" --broadcast "${W[@]}" --sender "$(addr CENTRAL_BANK)" \
  | sed -n '/^\[up-demo/p;/== Logs ==/,/^=====/p' | grep -vE '^(=====|## )'
[ "${PIPESTATUS[0]}" = 0 ] || die "demo failed"
echo "up: $CHAIN is running at $RPC with the demo deployed"
