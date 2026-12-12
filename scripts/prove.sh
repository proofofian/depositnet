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

OB=$(cat "$ONBOARDING_ADDR_FILE" 2>/dev/null); [ -n "$OB" ] || die "no MemberOnboarding address; run scripts/up.sh"
BC=$(addr BANK_C)
txrole(){ cast call "$TX_ALLOWLIST" "readAllowList(address)(uint256)" "$1" --rpc-url "$RPC" 2>&1 | filt; }
expect_role(){ # LABEL ADDRESS WANTED-ROLE
  local got; got=$(txrole "$2")
  if [ "$got" = "$3" ]; then echo "  $1 tx role $got, as expected"; else echo "  -> UNEXPECTED: $1 tx role $got, wanted $3"; fail=1; fi
}
expect_revert(){ # NAME ERROR-SIGNATURE cmd...   (empty signature: any revert)
  local n=$1 sig=$2; shift 2
  run "$n" "$@" | grep -iE "rc=|revert"; local rc=${PIPESTATUS[0]}
  local data; data=$(grep -oE 'data: "0x[0-9a-fA-F]*"' "$LOGDIR/$n.log" | head -1 | grep -oE '0x[0-9a-fA-F]*')
  if [ $rc = 0 ] || [ $rc = 2 ] || ! grep -qi 'revert' "$LOGDIR/$n.log"; then echo "  -> UNEXPECTED (wanted a revert)"; fail=1
  elif [ -z "$sig" ]; then echo "  -> REVERTED as expected"
  elif [ "${data:0:10}" = "$(cast sig "$sig")" ]; then
    echo "  -> REVERTED as expected: ${sig%%(*}($(cast decode-error --sig "$sig" "$data" 2>&1 | filt | paste -sd, -))"
  else echo "  -> UNEXPECTED revert (wanted $sig)"; fail=1; fi
}
OBSEND(){ local who=$1; shift; cast send "$OB" "$@" --rpc-url "$RPC" $(signer "$who"); }

echo "== e. two-officer onboarding (MemberOnboarding $OB)"
echo "-- e1. BANK_C sends 1 DEP"
expect refused prove-e1 "$SHOW" cast send "$OP" --value 1ether --rpc-url "$RPC" $(signer BANK_C)
echo "-- e2. MAKER proposes BANK_C"
expect_revert prove-e2 "NotOfficer(address)" OBSEND MAKER "propose(address)" "$BC"
echo "-- e3. OFFICER_1 proposes BANK_C"
ID=$(cast call "$OB" "proposalCount()(uint256)" --rpc-url "$RPC" 2>&1 | filt)
expect ok prove-e3 "status" OBSEND OFFICER_1 "propose(address)" "$BC"
echo "  proposal $ID approvals: $(cast call "$OB" "proposal(uint256)(address,uint256,bool)" "$ID" --rpc-url "$RPC" 2>&1 | filt | sed -n 2p) of $(cast call "$OB" "threshold()(uint256)" --rpc-url "$RPC" 2>&1 | filt)"
expect_role BANK_C "$BC" 0
expect refused prove-e3-transfer "$SHOW" cast send "$OP" --value 1ether --rpc-url "$RPC" $(signer BANK_C)
echo "-- e4. OFFICER_1 approves its own proposal again"
expect_revert prove-e4 "AlreadyApproved(uint256,address)" OBSEND OFFICER_1 "approve(uint256)" "$ID"
echo "-- e5. OFFICER_2 approves"
expect ok prove-e5 "status" OBSEND OFFICER_2 "approve(uint256)" "$ID"
expect_role BANK_C "$BC" 1
expect ok prove-e5-transfer "status" cast send "$OP" --value 1ether --rpc-url "$RPC" $(signer BANK_C)
echo "-- e6. OFFICER_2 suspends BANK_C"
expect ok prove-e6 "status" OBSEND OFFICER_2 "suspend(address)" "$BC"
expect_role BANK_C "$BC" 0
expect refused prove-e6-transfer "$SHOW" cast send "$OP" --value 1ether --rpc-url "$RPC" $(signer BANK_C)
echo "-- e7. OFFICER_1 suspends CENTRAL_BANK (a manager may not touch an admin)"
expect_revert prove-e7 "" OBSEND OFFICER_1 "suspend(address)" "$OP"
expect_role CENTRAL_BANK "$OP" 2
echo "-- e8. MemberOnboarding's own role"
expect_role MemberOnboarding "$OB" 3
echo "-- e9. OFFICER_1 suspends OFFICER_2 (officers cannot suspend each other)"
expect_revert prove-e9 "OfficerCannotBeSuspended(address)" OBSEND OFFICER_1 "suspend(address)" "$(addr OFFICER_2)"
expect_role OFFICER_2 "$(addr OFFICER_2)" 1

echo "== d. readAllowList roles (0 none, 1 enabled, 2 admin, 3 manager)"
printf '%-17s %-42s %s %s\n' role address tx deploy
for r in "${ROLES[@]}" VM_OWNER MemberOnboarding; do
  case $r in VM_OWNER) a=$VM_OWNER;; MemberOnboarding) a=$OB;; *) a=$(addr "$r");; esac
  t=$(txrole "$a")
  d=$(cast call "$DEPLOYER_ALLOWLIST" "readAllowList(address)(uint256)" "$a" --rpc-url "$RPC" 2>&1 | filt)
  printf '%-17s %-42s %s  %s\n' "$r" "$a" "$t" "$d"
done
[ $fail = 0 ] && echo "prove: all outcomes as expected" || die "prove: unexpected outcome(s) above"
