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

The roles are the treasury demo's accounts, Anvil's default test accounts 0 to 9, plus one outsider at index 10. Roles: 0 none, 1 enabled, 2 admin.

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

The central bank is the only admin of both lists, so it alone can add or remove institutions. The four deployers are the accounts the unchanged demo deploys contracts from.

## Try it locally

You need Linux or WSL, git, [Avalanche-CLI](https://github.com/ava-labs/avalanche-cli) and [Foundry](https://getfoundry.sh). Tested with Avalanche-CLI 1.9.7 (which installs avalanchego v1.14.0 and Subnet-EVM v0.8.0) and Foundry 1.10.1.

    git clone --recurse-submodules https://github.com/proofofian/depositnet
    cd depositnet
    ./scripts/up.sh
    ./scripts/prove.sh
    ./scripts/down.sh

`up.sh` creates the L1 from `genesis/depositnet.json`, deploys it to a local network and runs the treasury demo on it. `prove.sh` runs the permission checks below and exits non-zero if any result differs from the expected one. `down.sh` stops everything and confirms that no node process, port or leftover node folder remains. One full cycle takes about three minutes.

The demo signs with Anvil's default test mnemonic, which is public and only for local chains. On its first run `up.sh` copies it from Anvil's startup output into `~/.config/depositnet/anvil-default.mnemonic` (mode 600, outside the repo) and never prints it. Command output goes to log files under `~/scratch/depositnet/`, and what the scripts show is filtered to hide keys.

CI builds and tests the contracts, checks every script with `bash -n` and validates the permissions in `genesis/depositnet.json`; it does not start an Avalanche network, and the chain itself runs locally only.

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

Three complete rebuilds from scratch with these scripts gave the same results.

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
numbers other than 57 and the screen layout are illustrative.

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
