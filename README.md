# depositnet

A permissioned Avalanche L1 for tokenized bank deposits. It is a Subnet-EVM chain (chain id 77001, gas token DEP, proof of authority) whose genesis switches on two of Avalanche's built-in permission controls: a transaction allowlist and a contract-deployer allowlist. The [treasury-deposit-tokens](https://github.com/proofofian/treasury-deposit-tokens) contracts and their demo run on it unchanged, and an address that is not on the list is refused by the chain itself.

Local prototype, local network only. Not audited.

## Why a permissioned chain

treasury-deposit-tokens already enforces its rules inside the contracts: a KYC registry for every holder, maker-checker approval for large payments, and per-day limits. On a public chain, anyone can still send transactions and deploy contracts next to them, so the contracts have to defend themselves against everyone.

depositnet adds a second boundary below the contracts. Only onboarded institutions can send a transaction at all, and only named institutions can deploy contracts. An outsider's transaction is turned away by the node before any contract code runs.

## Architecture

```mermaid
flowchart TB
    subgraph Scripts["scripts/"]
        UP["up.sh<br/>create, deploy, run demo"]
        PROVE["prove.sh<br/>permission checks"]
        DOWN["down.sh<br/>stop and clean up"]
    end
    subgraph Local["Local Avalanche network"]
        PRIM["Primary Network<br/>2 avalanchego nodes, P-Chain"]
        subgraph L1["depositnet L1 node: Subnet-EVM v0.8.0, chain id 77001"]
            subgraph Pre["Precompiles, enabled in genesis"]
                TXA["Tx allowlist<br/>0x0200...0002"]
                DPA["Contract deployer allowlist<br/>0x0200...0000"]
            end
            VMGR["PoA validator manager<br/>predeployed by avalanche-cli"]
            subgraph Apps["treasury-deposit-tokens, unchanged"]
                DT["DepositToken<br/>WRSV, USDA, USDB"]
                KYC["KycRegistry"]
                SE["SettlementEngine"]
                TA["TreasuryAccount"]
            end
        end
    end
    UP -- "avalanche blockchain create and deploy" --> L1
    UP -- "forge script Demo.s.sol" --> Apps
    PROVE -- "cast send and cast call" --> Pre
    PRIM -- "registers the L1 and its validator" --> L1
    TXA -. "checks every sender" .-> Apps
    DPA -. "checks every contract creation" .-> Apps
```

The contracts are a git submodule pinned to a fixed treasury-deposit-tokens commit, so the code that runs here is exactly the code that is tested there.

## How a transaction gets in

```mermaid
flowchart TD
    T["Signed transaction"] --> A{"Sender on the<br/>tx allowlist?"}
    A -- no --> R1["Refused by the node<br/>cannot issue transaction from<br/>non-allow listed address"]
    A -- yes --> B{"Creates a contract?"}
    B -- no --> E["EVM runs it"]
    B -- yes --> C{"tx.origin on the<br/>deployer allowlist?"}
    C -- no --> R2["Refused<br/>not authorized to deploy a contract"]
    C -- yes --> E
    E --> K["Contract rules apply<br/>KYC, maker-checker, limits"]
```

Both checks happen in the chain, not in a wallet or an API in front of it. When a non-deployer's contract creation is forced through with a fixed gas limit, it is mined with status 0 and no code is left at the address.

## Who can do what

The roles are the treasury demo's accounts, Anvil's default test accounts 0 to 9, plus an outsider at index 10, two onboarding officers at 11 and 12, Bank C (a bank waiting to join) at 13, and the onboarding contract. Roles: 0 none, 1 enabled, 2 admin, 3 manager.

| Account | Address | Tx allowlist | Deployer allowlist |
|---|---|:---:|:---:|
| Central bank (chain admin) | 0xf39F...2266 | 2 | 2 |
| Bank A | 0x7099...79C8 | 1 | 1 |
| Bank B | 0x3C44...93BC | 1 | 1 |
| Settlement operator | 0x90F7...b906 | 1 | 1 |
| Acme admin | 0x15d3...6A65 | 1 | 1 |
| Acme treasurer (maker) | 0x9965...A4dc | 1 | 0 |
| Acme controller (checker) | 0x976E...0aa9 | 1 | 0 |
| Supplier A | 0x14dC...9955 | 1 | 0 |
| Supplier B | 0x2361...1E8f | 1 | 0 |
| Acme reserve | 0xa0Ee...9720 | 1 | 0 |
| Outsider | 0xBcd4...4096 | 0 | 0 |
| Validator manager owner | 0x8db9...52FC | 1 | 0 |
| Onboarding officer 1 | 0x71bE...5788 | 1 | 0 |
| Onboarding officer 2 | 0xFABB...694a | 1 | 0 |
| Bank C (waiting to join) | 0x1CBd...C9Ec | 0 | 0 |
| MemberOnboarding contract | 0x8A79...C318 | 3 | 0 |

The central bank is the only admin of both lists, and it alone can change admins, managers and deployers. Ordinary members of the tx allowlist can also be added and suspended through the [two-officer onboarding](#two-officer-onboarding) contract. The four deployers are the accounts the unchanged demo deploys contracts from.

## Try it locally

You need Linux or WSL, git, [Avalanche-CLI](https://github.com/ava-labs/avalanche-cli) and [Foundry](https://getfoundry.sh). Tested with Avalanche-CLI 1.9.7 (which installs avalanchego v1.14.0 and Subnet-EVM v0.8.0) and Foundry 1.10.1.

    git clone --recurse-submodules https://github.com/proofofian/depositnet
    cd depositnet
    ./scripts/up.sh
    ./scripts/prove.sh
    ./scripts/down.sh

`up.sh` creates the L1 from `genesis/depositnet.json`, deploys it to a local network, runs the treasury demo on it, then deploys the onboarding contract and gives it the Manager role. `prove.sh` runs the permission checks below and exits non-zero if any result differs from the expected one. `down.sh` stops everything and confirms that no node process, port or leftover node folder remains. One full cycle takes three to four minutes.

The demo signs with Anvil's default test mnemonic, which is public and only for local chains. On its first run `up.sh` copies it from Anvil's startup output into `~/.config/depositnet/anvil-default.mnemonic` (mode 600, outside the repo) and never prints it. Command output goes to log files under `~/scratch/depositnet/`, and what the scripts show is filtered to hide keys.

CI builds and tests the treasury contracts and the onboarding contract, checks every script with `bash -n` and validates the permissions in `genesis/depositnet.json`; it does not start an Avalanche network, and the chain itself runs locally only.

## What prove.sh showed

| Check | Result |
|---|---|
| Outsider sends 1 DEP to the central bank | Refused: cannot issue transaction from non-allow listed address |
| Acme treasurer (enabled, not a deployer) deploys a contract | Refused: not authorized to deploy a contract |
| Same deploy, forced through with a fixed gas limit | Mined with status 0, no code at the address |
| Settlement operator (a deployer) deploys the same contract | Succeeds |
| Central bank adds the outsider to the tx allowlist | Succeeds, and the outsider's transfer then succeeds |
| Central bank removes the outsider again | Succeeds, and the outsider's next transfer is refused |
| Read every account's role from both precompiles | Matches the table above |

Every rebuild from scratch with these scripts has given the same results.

## Two-officer onboarding

The central bank can change the tx allowlist directly, but banks want two people to sign off before a new institution gets in. [`MemberOnboarding`](onboarding/src/MemberOnboarding.sol) does that. `up.sh` deploys it with two officers and a threshold of 2, and the central bank gives it the tx allowlist's Manager role.

Subnet-EVM limits a manager to moving an address between none and enabled (`CanModify` in `precompile/allowlist/role.go`, v0.8.0). So the contract can let ordinary members in and out, but it can never create, change or remove an admin or another manager. The central bank keeps final control.

```mermaid
sequenceDiagram
    participant O1 as Officer 1
    participant O2 as Officer 2
    participant MO as MemberOnboarding (manager)
    participant TX as Tx allowlist
    participant BC as Bank C
    BC->>TX: send 1 DEP
    TX-->>BC: refused, not on the list
    O1->>MO: propose(Bank C)
    MO->>TX: readAllowList(Bank C)
    TX-->>MO: 0, so Bank C may be proposed
    Note over MO: 1 of 2 approvals, nothing changes yet
    O2->>MO: approve(id)
    MO->>TX: setEnabled(Bank C)
    BC->>TX: send 1 DEP
    TX-->>BC: accepted
    O2->>MO: suspend(Bank C)
    MO->>TX: setNone(Bank C)
    Note over BC: refused again
```

What `prove.sh` showed on the running chain:

| Check | Result |
|---|---|
| e1. Bank C sends 1 DEP | Refused: cannot issue transaction from non-allow listed address |
| e2. Acme treasurer proposes Bank C | Reverts: NotOfficer |
| e3. Officer 1 proposes Bank C | 1 of 2 approvals. Bank C still role 0, its transfer refused |
| e4. Officer 1 approves its own proposal again | Reverts: AlreadyApproved |
| e5. Officer 2 approves | Bank C role 1, its transfer succeeds |
| e6. Officer 2 suspends Bank C | Bank C role 0, its transfer refused again |
| e7. Officer 1 suspends the central bank | Refused by the chain ("execution reverted", with no reason attached); central bank still role 2 |
| e8. The contract's own role | 3 (manager) |
| e9. Officer 1 suspends Officer 2 | Reverts: OfficerCannotBeSuspended; Officer 2 still role 1 |

The reverts in e2, e4, e7 and e9 were caught when cast estimated gas, so nothing was sent. The contract has 15 unit tests in `onboarding/test/`, using a stand-in allowlist that follows the same manager rule.

Limits:

- Officers and the threshold are fixed when the contract is deployed. To change them, the central bank deploys a new contract, gives it the Manager role and removes the role from the old one.
- Proposals do not expire. An old proposal can still be approved later; the final approval checks again that the address still has no role.
- One officer can suspend an ordinary member, but not another officer. This is deliberate: letting someone in takes two people, cutting off a bad actor should not wait for a second. It also means one officer can cut off a member by mistake, and getting them back in takes a new proposal and two approvals. Officers are removed only by the central bank, which can call setNone directly as admin.
- The contract only manages the tx allowlist. A new member cannot deploy contracts unless the central bank adds it to the deployer allowlist.

## What the treasury demo showed

The demo ran unchanged on depositnet and printed exactly the same results as on Anvil:

| Step | Result |
|---|---|
| Acme's treasury opens at Bank A | $250,000 |
| Payment to Supplier A at the same bank | Supplier A $2,500 |
| Payment to Supplier B at Bank B, settled across banks | Supplier B $7,500; Bank A reserves $992,500; Bank B reserves $1,007,500 |
| Large payment, held for the controller's approval | Pending, then executed; Supplier A $32,500 |
| Sweep above $200,000 to Acme's reserve account | Treasury $200,000; Acme reserve $10,000 |

## What a web version could look like

These are concept mockups of a members console and a block explorer
for depositnet. The repo has no web front end. Roles, error texts,
balances and contract addresses come from the runs above. Block
numbers and the screen layout are illustrative: block 57 for the
forced deploy was real before the onboarding contract was added, and
it is now block 59 because `up.sh` sends two more transactions first.
The screens predate the onboarding contract, so they show the central
bank changing access directly.

Members console: who may transact and deploy, read from the two
allowlists, and the central bank changing an address's access.

<img src="docs/ui-members.png" alt="Concept mockup: depositnet members console listing each institution's transact and deploy roles" width="820">

Refused by the chain: an unknown sender turned away by the node, and
a member without deploy rights whose contract creation fails.

<img src="docs/ui-refused.png" alt="Concept mockup: two refusals with the exact node errors, an outsider transfer and a blocked contract deployment" width="820">

Interbank settlement: the three legs of Acme's $7,500 payment to a
supplier at another bank, and the balances after the demo.

<img src="docs/ui-settlement.png" alt="Concept mockup: a $7,500 payment settled in three legs, burn USDA, move WRSV, mint USDB, with final balances" width="820">

## Design choices

- **Permissions at genesis.** Both allowlists are active from the first block, so there is never a moment when the chain is open.
- **One admin.** The central bank alone can change either list. In production this would be a multisig or a governance contract, not a single key.
- **Deployers kept small.** Only the four institutions that deploy contracts in the demo may deploy. The treasurer, controller, suppliers and reserve account can transact but not deploy.
- **The validator manager owner is enabled.** avalanche-cli signs the proof-of-authority setup with that account during deployment, so it must be able to send transactions.
- **Cross-chain messaging off.** ICM, Avalanche's cross-chain messaging, is turned off. This chain does not need it, and its deployer account is not on either allowlist.
- **Signing without unlocked accounts.** The demo expects Anvil's unlocked accounts. Subnet-EVM has none, so `up.sh` gives forge the same accounts from the test mnemonic. The demo script itself is unchanged.

## Limits of this prototype

- Local network only, one L1 validator, public test keys. Not audited.
- Avalanche-CLI has been in maintenance mode since December 2025 (security and critical fixes only), according to its README.
- Every rebuild produces the same subnet ID, blockchain ID and contract addresses, because the local network starts from a fixed state.
- Subnet-EVM only makes blocks when there are transactions, so an idle chain does not advance.
- The allowlists control who may transact and deploy. They do not limit what an enabled account does; that is left to the contracts.

## Related work

- [treasury-deposit-tokens](https://github.com/proofofian/treasury-deposit-tokens): the deposit token, settlement and treasury contracts that run here
- [spendgate](https://github.com/proofofian/spendgate): a Cosmos SDK layer 1 with a custom module for agent spending limits

## Author

Ian Staley. MIT License.
