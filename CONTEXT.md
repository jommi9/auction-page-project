# Daily Auction - Implementation Context

## Project Overview

This is an EVM implementation of a daily auction system inspired by [the-daily-auction](https://github.com/neelsomani/the-daily-auction), targeting Base L2.

## What Was Built

### Smart Contracts

1. **`src/DailyAuction.sol`** - Main upgradeable auction contract (UUPS proxy pattern)
   - Daily auctions where highest bidder wins each calendar day
   - Pull-based refunds for losers
   - Settler incentives (small fee per loser processed)
   - Pausable, upgradeable via UUPS

2. **`src/interfaces/IDailyAuction.sol`** - Contract interface

3. **`script/Deploy.s.sol`** - Deployment script for proxy + implementation

4. **`script/Upgrade.s.sol`** - Upgrade script for future versions

5. **`test/DailyAuction.t.sol`** - Comprehensive test suite

### Key Parameters

| Parameter | Value |
|-----------|-------|
| Minimum First Bid | 0.001 ETH |
| Minimum Bid Increment | 0.001 ETH |
| Loser Fee (settler reward) | 0.0001 ETH |
| Max Bidders Per Day | 10,000 |

### Architecture Decisions

- **UUPS Proxy**: Chosen over Transparent Proxy for gas efficiency
- **Pull-based Refunds**: Users claim refunds via `claimRefund()` to prevent DoS
- **Batched Settlement**: Settle in batches to avoid gas limits with many bidders
- **Custom Reentrancy Guard**: OZ v5 removed upgradeable ReentrancyGuard, so implemented inline

## Current Status

- ✅ Contracts compile successfully
- ⚠️ Tests need `receive()` functions added to test contracts (partially done)
- ✅ Deployment scripts ready
- ✅ Base L2 RPC configured in foundry.toml

## Next Steps

1. Run full test suite: `forge test -vvv`
2. Fix any remaining test issues
3. Deploy to Base Sepolia testnet
4. Manual testing on testnet
5. Security review before mainnet

## Commands

```bash
# Build
forge build

# Test
forge test -vvv

# Deploy to testnet (set PRIVATE_KEY env var first)
forge script script/Deploy.s.sol:DeployTestnetScript --rpc-url base_sepolia --broadcast

# Verify contract
forge verify-contract <ADDRESS> DailyAuction --rpc-url base_sepolia
```

## Environment Variables Needed

```
PRIVATE_KEY=<deployer private key>
RECIPIENT_ADDRESS=<address to receive winning bids>
ADMIN_ADDRESS=<admin address>
BASESCAN_API_KEY=<for contract verification>
```
