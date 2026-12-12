#!/bin/bash
# Prove the chain-level permissions on a running depositnet. Exits non-zero
# if any outcome differs from the expected one.
source "$(dirname "$0")/common.sh"
RPC=$(rpc_url); [ -n "$RPC" ] || die "depositnet is not running"
OP=$(addr CENTRAL_BANK); OUT=$(addr OUTSIDER)
fail=0
expect(){ # expect ok|refused NAME SHOW-PATTERN cmd...
  local want=$1 n=$2 pat=$3; shift 3
  run "$n" "$@" | grep -iE "$pat|rc="; local rc=${PIPESTATUS[0]}
  if [ "$want" = ok ] && [ $rc = 0 ] && ! grep -qE '^status +0' "$LOGDIR/$n.log"; then echo "  -> OK as expected"
  elif [ "$want" = refused ] && [ $rc != 2 ] && { [ $rc != 0 ] || grep -qE "^status +0" "$LOGDIR/$n.log"; } && filt < "$LOGDIR/$n.log" | grep -qiE "non-allow listed|not authorized to deploy"; then echo "  -> REFUSED as expected"
  else echo "  -> UNEXPECTED (wanted $want)"; fail=1; fi
}
SHOW='status|error|rror|revert|allow|blockNumber'
echo "== a. outsider sends 1 DEP to the operator"
expect refused prove-a "$SHOW" cast send "$OP" --value 1ether --rpc-url "$RPC" $(signer OUTSIDER)

INIT=0x600a600c600039600a6000f3602a60005260206000f3   # deploys a 10-byte contract that returns 42
echo "== b. MAKER (tx-enabled, not a deployer) deploys a small contract"
expect refused prove-b "$SHOW" cast send --rpc-url "$RPC" $(signer MAKER) --create "$INIT"
echo "== b2. same, with a fixed gas limit so it skips estimation and reaches the chain"
N=$(cast nonce "$(addr MAKER)" --rpc-url "$RPC" 2>/dev/null)
run prove-b2 cast send --rpc-url "$RPC" $(signer MAKER) --gas-limit 200000 --create "$INIT" | grep -iE "status|blockNumber|rc="
WOULD=$(cast compute-address "$(addr MAKER)" --nonce "$N" 2>/dev/null | grep -oE '0x[0-9a-fA-F]{40}')
CODE=$(cast code "$WOULD" --rpc-url "$RPC" 2>&1 | filt)
echo "  code at would-be address $WOULD: $CODE"
if grep -qE '^status +0' "$LOGDIR/prove-b2.log" && [ "$CODE" = 0x ]; then echo "  -> REFUSED on-chain as expected (mined, status 0, no contract)"
else echo "  -> UNEXPECTED (wanted a failed create)"; fail=1; fi
echo "== b'. control: OPERATOR (enabled deployer) deploys the same contract"
expect ok prove-b-control "status|contractAddress" cast send --rpc-url "$RPC" $(signer OPERATOR) --create "$INIT"

echo "== c. operator enables outsider, outsider transfers, operator removes it"
expect ok prove-c1 "status" cast send "$TX_ALLOWLIST" "setEnabled(address)" "$OUT" --rpc-url "$RPC" $(signer CENTRAL_BANK)
expect ok prove-c2 "status" cast send "$OP" --value 1ether --rpc-url "$RPC" $(signer OUTSIDER)
expect ok prove-c3 "status" cast send "$TX_ALLOWLIST" "setNone(address)" "$OUT" --rpc-url "$RPC" $(signer CENTRAL_BANK)
expect refused prove-c4 "$SHOW" cast send "$OP" --value 1ether --rpc-url "$RPC" $(signer OUTSIDER)

echo "== d. readAllowList roles (0 none, 1 enabled, 2 admin, 3 manager)"
printf '%-13s %-42s %s %s\n' role address tx deploy
for r in "${ROLES[@]}" VM_OWNER; do
  a=$([ "$r" = VM_OWNER ] && echo "$VM_OWNER" || addr "$r")
  t=$(cast call "$TX_ALLOWLIST" "readAllowList(address)(uint256)" "$a" --rpc-url "$RPC" 2>&1 | filt)
  d=$(cast call "$DEPLOYER_ALLOWLIST" "readAllowList(address)(uint256)" "$a" --rpc-url "$RPC" 2>&1 | filt)
  printf '%-13s %-42s %s  %s\n' "$r" "$a" "$t" "$d"
done
[ $fail = 0 ] && echo "prove: all outcomes as expected" || die "prove: unexpected outcome(s) above"
