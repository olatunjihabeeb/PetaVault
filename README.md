# PetaVault

A synthetic asset protocol on Stacks that provides exposure to the data storage innovation sector. Users lock STX as collateral to mint PVLT, a SIP-010 fungible token that tracks a data-storage sector index price. Positions are managed through collateralized vaults with on-chain liquidation mechanics.

---

## Features

- **Collateralized Vaults** — Lock STX to mint synthetic PVLT tokens at a minimum 150% collateral ratio.
- **Oracle-Driven Pricing** — An authorized oracle submits the uSTX/PVLT index price; prices stale beyond ~1 hour are rejected.
- **Liquidation Engine** — Undercollateralized vaults (below 120% ratio) can be liquidated by any participant who holds the required PVLT balance. Liquidators receive a 10% bonus on the seized collateral.
- **Multi-Vault Support** — Each principal can hold up to 10 concurrent vaults.
- **Protocol Fees** — A 0.5% mint fee is accrued on every PVLT issuance and redeemable by the fee recipient.
- **SIP-010 Compliant** — PVLT is a standard Stacks fungible token transferable by any compatible wallet or protocol.
- **Emergency Pause** — The contract owner can halt all user-facing operations instantly.
- **Hard Supply Cap** — Total PVLT supply is capped at 1,000,000,000 PVLT (1 billion tokens, 6 decimals).

---

## Contract Parameters

| Parameter | Value | Description |
|---|---|---|
| `MIN-COLLATERAL-RATIO` | 150% (15000 bps) | Minimum ratio to open or maintain a vault |
| `LIQUIDATION-RATIO` | 120% (12000 bps) | Ratio below which a vault becomes liquidatable |
| `LIQUIDATION-BONUS` | 10% (1000 bps) | Bonus paid to liquidators on seized collateral |
| `MINT-FEE-BPS` | 0.5% (50 bps) | Protocol fee charged on every mint |
| `MAX-PRICE-AGE` | 360 blocks (~1 hour) | Maximum age of an accepted oracle price |
| `SUPPLY-CAP` | 1,000,000,000 PVLT | Hard cap on total PVLT in circulation |
| `PRECISION` | 1,000,000 | Decimal precision multiplier (6 decimals) |

---

## Contract Functions

### Admin

#### `set-paused`
```
(set-paused (paused bool))
```
Pause or unpause all public vault and transfer operations. Only callable by `CONTRACT-OWNER`.

---

#### `set-oracle-address`
```
(set-oracle-address (new-oracle principal))
```
Designate the principal authorized to submit oracle prices. Only callable by `CONTRACT-OWNER`.

---

#### `set-fee-recipient`
```
(set-fee-recipient (new-recipient principal))
```
Update the address that receives withdrawn protocol fees. Only callable by `CONTRACT-OWNER`.

---

#### `submit-price`
```
(submit-price (new-price uint))
```
Submit a new oracle price in uSTX per 1 PVLT (6-decimal precision). Callable by `CONTRACT-OWNER` or the designated oracle address. Rejects zero values.

---

#### `withdraw-fees`
```
(withdraw-fees)
```
Mint all accrued protocol fees to the current fee recipient and reset the accrued balance to zero. Only callable by `CONTRACT-OWNER`.

---

### Vault Operations

#### `open-vault`
```
(open-vault (collateral-ustx uint) (pvlt-to-mint uint))
```
Lock `collateral-ustx` micro-STX and mint `pvlt-to-mint` PVLT tokens into a new vault. The position must meet or exceed the 150% minimum collateral ratio. A 0.5% mint fee is accrued to the protocol. Returns the new vault ID on success.

---

#### `deposit-collateral`
```
(deposit-collateral (vault-id uint) (collateral-ustx uint))
```
Add additional STX collateral to an existing vault to improve its collateral ratio. Only the vault owner may call this function. Returns the updated total collateral amount.

---

#### `mint-pvlt`
```
(mint-pvlt (vault-id uint) (pvlt-amount uint))
```
Mint additional PVLT against an existing vault. The vault must remain at or above the 150% minimum collateral ratio after minting. A 0.5% mint fee is accrued. Returns the updated total debt for the vault.

---

#### `repay-pvlt`
```
(repay-pvlt (vault-id uint) (pvlt-amount uint))
```
Burn PVLT tokens to reduce an existing vault's outstanding debt. If `pvlt-amount` exceeds the current debt, only the actual debt amount is burned. Returns the remaining debt after repayment.

---

#### `withdraw-collateral`
```
(withdraw-collateral (vault-id uint) (withdraw-ustx uint))
```
Withdraw excess STX collateral from a vault. The vault must maintain at least the 150% minimum collateral ratio after withdrawal (this check is skipped when the vault has zero debt). Returns the updated collateral amount.

---

#### `close-vault`
```
(close-vault (vault-id uint))
```
Fully close a vault by burning all outstanding PVLT debt and returning all locked collateral to the owner. The caller must hold a PVLT balance sufficient to cover the full debt. Deletes the vault record on success.

---

### Liquidation

#### `liquidate`
```
(liquidate (vault-id uint))
```
Liquidate an undercollateralized vault whose collateral ratio has fallen below 120%. The liquidator burns the vault's entire PVLT debt and receives the equivalent collateral value plus a 10% bonus. Any collateral remaining after the liquidator's payout is returned to the original vault owner. Returns a summary of the debt burned, collateral seized, and residual amount returned.

---

### SIP-010 Token Transfer

#### `transfer`
```
(transfer (amount uint) (sender principal) (recipient principal) (memo (optional (buff 34))))
```
Transfer PVLT tokens from `sender` to `recipient`. The transaction sender must match `sender`. An optional 34-byte memo may be included. Reverts if the contract is paused.

---

### Read-Only Functions

| Function | Returns |
|---|---|
| `get-contract-owner` | `CONTRACT-OWNER` principal |
| `is-paused` | `bool` — current pause state |
| `get-total-supply` | `uint` — tracked total PVLT supply |
| `get-total-collateral` | `uint` — total locked STX in uSTX |
| `get-oracle-price` | `{ price, last-update }` |
| `get-vault (vault-id)` | Optional vault record |
| `get-owner-vaults (owner)` | List of vault IDs for a principal |
| `get-accrued-fees` | `uint` — unclaimed fee balance |
| `get-fee-recipient` | Current fee recipient principal |
| `get-pvlt-balance (who)` | PVLT token balance of a principal |
| `get-collateral-ratio (vault-id)` | Optional collateral ratio in basis points |
| `is-vault-safe (vault-id)` | `bool` — whether ratio >= 150% |
| `is-vault-liquidatable (vault-id)` | `bool` — whether ratio < 120% |
| `max-mintable-pvlt (collateral-ustx)` | Maximum PVLT mintable for a given STX amount |
| `pvlt-to-ustx (pvlt-amount)` | uSTX value of a PVLT amount at current price |
| `get-protocol-stats` | Snapshot of key protocol state variables |
| `get-name` | `"PetaVault Synthetic"` |
| `get-symbol` | `"PVLT"` |
| `get-decimals` | `6` |
| `get-balance (who)` | SIP-010 PVLT balance |
| `get-total-supply-sip010` | SIP-010 total token supply |
| `get-token-uri` | Token metadata URI |

---

## Error Codes

| Code | Constant | Description |
|---|---|---|
| `u100` | `ERR-NOT-OWNER` | Caller is not the contract owner or oracle |
| `u101` | `ERR-PAUSED` | Contract is currently paused |
| `u102` | `ERR-ZERO-AMOUNT` | Amount must be greater than zero |
| `u103` | `ERR-INSUFFICIENT-BALANCE` | Insufficient PVLT or STX balance |
| `u104` | `ERR-VAULT-NOT-FOUND` | No vault exists with the given ID |
| `u105` | `ERR-NOT-VAULT-OWNER` | Caller does not own the vault |
| `u106` | `ERR-UNDERCOLLATERALIZED` | Withdrawal would breach minimum collateral ratio |
| `u107` | `ERR-ALREADY-COLLATERAL` | Reserved |
| `u108` | `ERR-SAFE-VAULT` | Vault is above liquidation threshold |
| `u109` | `ERR-PRICE-STALE` | Oracle price has not been updated within MAX-PRICE-AGE blocks |
| `u110` | `ERR-INVALID-PRICE` | Submitted price is zero or invalid |
| `u111` | `ERR-EXCEEDS-SUPPLY-CAP` | Mint would exceed the 1 billion PVLT supply cap |
| `u112` | `ERR-BELOW-MIN-COLLAT` | Opening or minting would breach minimum collateral ratio |
| `u113` | `ERR-ORACLE-NOT-SET` | Reserved |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.x or later
- [Node.js](https://nodejs.org/) 18+ (optional, for integration tests)

### Setup

1. Clone the repository:

```bash
git clone https://github.com/your-org/petavault.git
cd petavault
```

2. Install Clarinet if not already installed:

```bash
brew install clarinet
```

Or using the installer script:

```bash
curl -L https://github.com/hirosystems/clarinet/releases/latest/download/clarinet-linux-x64.tar.gz | tar xz
sudo mv clarinet /usr/local/bin
```

3. Verify the project structure:

```bash
clarinet check
```

4. Run the test suite:

```bash
clarinet test
```

5. Launch a local Clarinet console to interact with the contract:

```bash
clarinet console
```

---

## Deployment

### Local Devnet

Start a local Stacks devnet and deploy all contracts:

```bash
clarinet devnet start
```

Contracts are deployed automatically based on `Clarinet.toml`. The deploying address becomes `CONTRACT-OWNER`.

### Testnet

1. Configure your deployer account in `settings/Testnet.toml` with a funded testnet STX address.

2. Deploy to Stacks testnet:

```bash
clarinet deployments apply --testnet
```

3. After deployment, submit an initial oracle price before any vault operations are possible:

```clarity
(contract-call? .petavault submit-price u1500000)
```

This sets the price to 1.5 STX per PVLT (1,500,000 uSTX with 6-decimal precision).

### Mainnet

1. Configure your deployer account in `settings/Mainnet.toml`.

2. Review all constants — particularly `CONTRACT-OWNER`, `SUPPLY-CAP`, and `MIN-COLLATERAL-RATIO` — before deploying to mainnet, as they are immutable after deployment.

3. Deploy:

```bash
clarinet deployments apply --mainnet
```

4. After deployment:
   - Call `set-oracle-address` to assign a dedicated oracle principal.
   - Call `set-fee-recipient` to designate the protocol fee address.
   - Submit an initial price via `submit-price` from the oracle address.
   - Verify the deployment with `get-protocol-stats`.

---

## Usage Example

The following sequence opens a vault and mints PVLT using the Clarinet console or a Stacks transaction:

```clarity
;; 1. Submit an oracle price: 2 STX per PVLT
(contract-call? .petavault submit-price u2000000)

;; 2. Open a vault: lock 300 STX, mint 100 PVLT
;;    Collateral ratio = 300,000,000 uSTX / (100,000,000 * 2) = 150% (minimum)
(contract-call? .petavault open-vault u300000000 u100000000)

;; 3. Deposit additional collateral to vault ID 1
(contract-call? .petavault deposit-collateral u1 u50000000)

;; 4. Repay 50 PVLT of debt on vault ID 1
(contract-call? .petavault repay-pvlt u1 u50000000)

;; 5. Close vault ID 1 entirely
(contract-call? .petavault close-vault u1)
```

---

## License

MIT