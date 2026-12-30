# SEAL

[SEAL](src/SEAL.sol) is a fixed-supply ERC-20. Its constructor makes a single
mint to the immediate deployer (`msg.sender`). For the Base launch, that
deployer is the factory. Deploying directly from a wallet would give that
wallet the entire supply.

## Deployment parameters

| Parameter | Value |
| --- | --- |
| Network | Base (chain ID 8453) |
| Contract | `src/SEAL.sol:SEAL` |
| Constructor arguments | None (`[]`) |
| ETH sent to constructor | 0 |
| Name and symbol | `SEAL` |
| Decimals | 18 |
| Whole tokens | 1,000,000,000 |
| Total supply in base units | `1000000000000000000000000000` |

The launch operator supplies the manifest and deploys through
`ProjectFactory.launchCustom`. The token needs no linked libraries,
application contracts, external addresses or initialization calls.

The factory handles distribution after the mint. It sends 100,000,000 SEAL
to the swarm distributor, allocates 800,000,000 SEAL to seed the native ETH
pool and forwards the remainder to
`0xff3e8d9ba776662ca6ed1420ee366afb436d2684`. The launch uses a 6.5 ETH
opening market cap, a 1.25% pool fee and tick spacing of 60. These settings
belong to the launch. SEAL charges no transfer fee.

## After launch

The operator should verify the deployed bytecode and metadata on Base, then
check the single mint event and subsequent distribution against the launch
receipt. The factory has the same permissions as any other holder. There is
no owner, configuration, upgrade, pause, freeze, recovery, burn or further
mint function.

Holders control their balances and approvals. Transfers to the zero address
revert. Tokens sent to a contract that cannot transfer them out, including
SEAL itself, cannot be recovered. Approve only the amount needed. A maximum
`uint256` approval remains unlimited until replaced or revoked with
`approve(spender, 0)`.

## Local checks

Use Foundry with Solidity 0.8.26 installed. The build targets Cancun with
200 optimizer runs and `bytecode_hash = "none"`. The required OpenZeppelin
Contracts 5.4.0 sources and [MIT license](lib/openzeppelin-contracts/LICENSE)
are vendored under `lib/openzeppelin-contracts/`. No dependency installation,
RPC, credentials or network access is required.

```sh
forge build
FOUNDRY_FUZZ_SEED=0xe6ee593f28ea34a3e5b4b7a9513b835d02a6263d4e4299bbee23a0e2778df2eb forge test
forge fmt --check
```

[The tests](test/SEAL.t.sol) check direct and CREATE2 deployments, mint and
transfer events, supply conservation, allowance spending and failure rollback.
They simulate the token transfers for distribution, claims, buys and sells.
The launch verifier separately exercises pool initialization and swaps with
Uniswap v4. Independent review is still required before release.
