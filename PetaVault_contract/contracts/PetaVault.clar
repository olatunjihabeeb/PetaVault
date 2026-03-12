;; PetaVault
;; A synthetic asset contract for data storage innovation sector exposure.
;; Users can mint synthetic PVLT tokens by locking STX as collateral,
;; track a data-storage sector index price, and redeem or liquidate positions.

;; ============================================================
;; Constants
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER             (err u100))
(define-constant ERR-PAUSED               (err u101))
(define-constant ERR-ZERO-AMOUNT          (err u102))
(define-constant ERR-INSUFFICIENT-BALANCE (err u103))
(define-constant ERR-VAULT-NOT-FOUND      (err u104))
(define-constant ERR-NOT-VAULT-OWNER      (err u105))
(define-constant ERR-UNDERCOLLATERALIZED  (err u106))
(define-constant ERR-ALREADY-COLLATERAL   (err u107))
(define-constant ERR-SAFE-VAULT          (err u108))
(define-constant ERR-PRICE-STALE         (err u109))
(define-constant ERR-INVALID-PRICE       (err u110))
(define-constant ERR-EXCEEDS-SUPPLY-CAP  (err u111))
(define-constant ERR-BELOW-MIN-COLLAT    (err u112))
(define-constant ERR-ORACLE-NOT-SET      (err u113))

;; Collateral ratio constants (basis points, 10000 = 100%)
;; Minimum collateral ratio to open/maintain a vault: 150%
(define-constant MIN-COLLATERAL-RATIO u15000)
;; Liquidation threshold: 120%
(define-constant LIQUIDATION-RATIO u12000)
;; Liquidation bonus paid to liquidator: 10%
(define-constant LIQUIDATION-BONUS u1000)
;; Protocol fee on minting: 0.5% (50 basis points)
(define-constant MINT-FEE-BPS u50)
;; Basis-point denominator
(define-constant BPS u10000)
;; Max price staleness in blocks (~1 hour at ~10s/block)
(define-constant MAX-PRICE-AGE u360)
;; Hard supply cap for synthetic PVLT tokens (1 billion, 6 decimals)
(define-constant SUPPLY-CAP u1000000000000000)
;; Precision multiplier (1e6 decimals)
(define-constant PRECISION u1000000)

;; ============================================================
;; Data Variables
;; ============================================================

(define-data-var contract-paused bool false)
(define-data-var total-supply uint u0)
(define-data-var total-collateral uint u0)
(define-data-var fee-recipient principal CONTRACT-OWNER)
(define-data-var accrued-fees uint u0)
;; Oracle data
(define-data-var oracle-price uint u0)          ;; price in uSTX per 1 PVLT (6 decimals)
(define-data-var oracle-last-update uint u0)    ;; block height of last price update
(define-data-var oracle-address principal CONTRACT-OWNER)
;; Vault id counter
(define-data-var next-vault-id uint u1)
;; Side-channel for filter predicate
(define-data-var vault-id-to-remove uint u0)

;; ============================================================
;; Fungible Token Definition
;; ============================================================

(define-fungible-token pvlt-token)

;; ============================================================
;; Data Maps
;; ============================================================

;; Vault: tracks each collateral position
(define-map vaults
  { vault-id: uint }
  {
    owner: principal,
    collateral-stx: uint,   ;; locked STX in micro-STX
    debt-pvlt: uint,        ;; minted PVLT tokens (6 decimals)
    opened-at: uint         ;; block height
  }
)

;; Index from owner principal to their list of vault ids (max 10 vaults per user)
(define-map owner-vaults
  { owner: principal }
  { vault-ids: (list 10 uint) }
)

;; ============================================================
;; Read-Only Helpers
;; ============================================================

(define-read-only (get-contract-owner)
  CONTRACT-OWNER
)

(define-read-only (is-paused)
  (var-get contract-paused)
)

(define-read-only (get-total-supply)
  (var-get total-supply)
)

(define-read-only (get-total-collateral)
  (var-get total-collateral)
)

(define-read-only (get-oracle-price)
  {
    price: (var-get oracle-price),
    last-update: (var-get oracle-last-update)
  }
)

(define-read-only (get-vault (vault-id uint))
  (map-get? vaults { vault-id: vault-id })
)

(define-read-only (get-owner-vaults (owner principal))
  (default-to { vault-ids: (list) } (map-get? owner-vaults { owner: owner }))
)

(define-read-only (get-accrued-fees)
  (var-get accrued-fees)
)

(define-read-only (get-fee-recipient)
  (var-get fee-recipient)
)

(define-read-only (get-pvlt-balance (who principal))
  (ft-get-balance pvlt-token who)
)

;; Compute collateral ratio for a vault in basis points (10000 = 100%).
;; Returns (some ratio-bps) or none if price is zero or debt is zero.
(define-read-only (get-collateral-ratio (vault-id uint))
  (match (map-get? vaults { vault-id: vault-id })
    vault
      (let (
        (price (var-get oracle-price))
        (debt  (get debt-pvlt vault))
        (coll  (get collateral-stx vault))
      )
        (if (or (is-eq price u0) (is-eq debt u0))
          none
          ;; ratio = (collateral_uSTX * BPS * PRECISION) / (debt_pvlt * price_uSTX_per_pvlt)
          ;; price is uSTX per 1 PVLT (at PRECISION decimals),
          ;; so debt_value_uSTX = debt * price / PRECISION
          (some (/ (* coll BPS PRECISION) (* debt price)))
        )
      )
    none
  )
)

;; Check whether a vault is safely collateralized (ratio >= MIN-COLLATERAL-RATIO).
(define-read-only (is-vault-safe (vault-id uint))
  (match (get-collateral-ratio vault-id)
    ratio (>= ratio MIN-COLLATERAL-RATIO)
    false
  )
)

;; Check whether a vault is eligible for liquidation (ratio < LIQUIDATION-RATIO).
(define-read-only (is-vault-liquidatable (vault-id uint))
  (match (get-collateral-ratio vault-id)
    ratio (< ratio LIQUIDATION-RATIO)
    false
  )
)

;; Compute the maximum PVLT that can be minted against a given STX amount at current price.
;; Enforces MIN-COLLATERAL-RATIO.
;; max_pvlt = (collateral_uSTX * PRECISION * BPS) / (price * MIN-COLLATERAL-RATIO)
(define-read-only (max-mintable-pvlt (collateral-ustx uint))
  (let ((price (var-get oracle-price)))
    (if (is-eq price u0)
      u0
      (/ (* collateral-ustx PRECISION BPS) (* price MIN-COLLATERAL-RATIO))
    )
  )
)

;; Compute STX value (in uSTX) of a given PVLT amount at current oracle price.
(define-read-only (pvlt-to-ustx (pvlt-amount uint))
  (/ (* pvlt-amount (var-get oracle-price)) PRECISION)
)

;; Return a snapshot of key protocol statistics.
(define-read-only (get-protocol-stats)
  {
    total-supply:       (var-get total-supply),
    total-collateral:   (var-get total-collateral),
    oracle-price:       (var-get oracle-price),
    oracle-last-update: (var-get oracle-last-update),
    accrued-fees:       (var-get accrued-fees),
    next-vault-id:      (var-get next-vault-id),
    is-paused:          (var-get contract-paused),
    current-block:      stacks-block-height
  }
)

;; ============================================================
;; SIP-010 Read-Only Interface
;; ============================================================

(define-read-only (get-name)
  (ok "PetaVault Synthetic")
)

(define-read-only (get-symbol)
  (ok "PVLT")
)

(define-read-only (get-decimals)
  (ok u6)
)

(define-read-only (get-balance (who principal))
  (ok (ft-get-balance pvlt-token who))
)

(define-read-only (get-total-supply-sip010)
  (ok (ft-get-supply pvlt-token))
)

(define-read-only (get-token-uri)
  (ok (some u"https://petavault.io/token-metadata.json"))
)

;; ============================================================
;; Private Helpers
;; ============================================================

(define-private (assert-not-paused)
  (ok (asserts! (not (var-get contract-paused)) ERR-PAUSED))
)

(define-private (assert-owner)
  (ok (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER))
)

(define-private (assert-fresh-price)
  (let ((last (var-get oracle-last-update)))
    (ok (asserts!
      (and
        (> last u0)
        (<= (- stacks-block-height last) MAX-PRICE-AGE)
      )
      ERR-PRICE-STALE
    ))
  )
)

;; Append a vault-id to an owner's vault list.
(define-private (add-vault-to-owner (owner principal) (vault-id uint))
  (let (
    (existing (get vault-ids (get-owner-vaults owner)))
    (updated  (unwrap-panic (as-max-len? (append existing vault-id) u10)))
  )
    (map-set owner-vaults { owner: owner } { vault-ids: updated })
    true
  )
)

;; Filter predicate used in remove-vault-from-owner.
;; Keeps vault ids that are NOT equal to vault-id-to-remove.
(define-private (remove-vault-filter (id uint))
  (not (is-eq id (var-get vault-id-to-remove)))
)

;; Remove a vault-id from an owner's vault list.
(define-private (remove-vault-from-owner (owner principal) (vault-id uint))
  (let (
    (existing (get vault-ids (get-owner-vaults owner)))
    (updated  (filter remove-vault-filter existing))
  )
    (map-set owner-vaults { owner: owner } { vault-ids: updated })
    true
  )
)

;; ============================================================
;; Admin Functions
;; ============================================================

;; Pause or unpause the contract. Only callable by CONTRACT-OWNER.
(define-public (set-paused (paused bool))
  (begin
    (try! (assert-owner))
    (var-set contract-paused paused)
    (ok paused)
  )
)

;; Designate the address authorized to submit oracle prices.
(define-public (set-oracle-address (new-oracle principal))
  (begin
    (try! (assert-owner))
    (var-set oracle-address new-oracle)
    (ok new-oracle)
  )
)

;; Update the fee recipient address.
(define-public (set-fee-recipient (new-recipient principal))
  (begin
    (try! (assert-owner))
    (var-set fee-recipient new-recipient)
    (ok new-recipient)
  )
)

;; Submit a new oracle price (uSTX per 1 PVLT, with PRECISION decimals).
;; Callable by CONTRACT-OWNER or the designated oracle address.
(define-public (submit-price (new-price uint))
  (begin
    (asserts!
      (or (is-eq tx-sender CONTRACT-OWNER)
          (is-eq tx-sender (var-get oracle-address)))
      ERR-NOT-OWNER
    )
    (asserts! (> new-price u0) ERR-INVALID-PRICE)
    (var-set oracle-price new-price)
    (var-set oracle-last-update stacks-block-height)
    (ok new-price)
  )
)

;; Mint accrued protocol fees to the fee-recipient.
;; Only callable by CONTRACT-OWNER.
(define-public (withdraw-fees)
  (let (
    (amount    (var-get accrued-fees))
    (recipient (var-get fee-recipient))
  )
    (try! (assert-owner))
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (var-set accrued-fees u0)
    (try! (ft-mint? pvlt-token amount recipient))
    (ok amount)
  )
)

;; ============================================================
;; Core Vault Operations
;; ============================================================

;; Open a new vault: lock STX collateral and mint PVLT synthetic tokens.
;;
;; Parameters:
;;   collateral-ustx - uSTX amount to lock as collateral
;;   pvlt-to-mint    - PVLT token amount to mint (6 decimals)
;;
;; The vault must be opened at >= MIN-COLLATERAL-RATIO (150%).
;; A mint fee of MINT-FEE-BPS (0.5%) is accrued to the protocol.
(define-public (open-vault (collateral-ustx uint) (pvlt-to-mint uint))
  (begin
    (try! (assert-not-paused))
    (try! (assert-fresh-price))
    (asserts! (> collateral-ustx u0) ERR-ZERO-AMOUNT)
    (asserts! (> pvlt-to-mint u0) ERR-ZERO-AMOUNT)

    (let (
      (vault-id   (var-get next-vault-id))
      (price      (var-get oracle-price))
      (fee-amount (/ (* pvlt-to-mint MINT-FEE-BPS) BPS))
      (new-supply (+ (var-get total-supply) pvlt-to-mint))
      ;; Verify collateral ratio: ratio_bps = collateral * BPS * PRECISION / (debt * price)
      (ratio-bps  (/ (* collateral-ustx BPS PRECISION)
                     (* pvlt-to-mint price)))
    )
      (asserts! (<= new-supply SUPPLY-CAP) ERR-EXCEEDS-SUPPLY-CAP)
      (asserts! (>= ratio-bps MIN-COLLATERAL-RATIO) ERR-BELOW-MIN-COLLAT)

      ;; Lock STX collateral in the contract
      (try! (stx-transfer? collateral-ustx tx-sender (as-contract tx-sender)))

      ;; Mint PVLT to the vault owner
      (try! (ft-mint? pvlt-token pvlt-to-mint tx-sender))

      ;; Accrue the protocol mint fee
      (var-set accrued-fees (+ (var-get accrued-fees) fee-amount))

      ;; Store vault record
      (map-set vaults
        { vault-id: vault-id }
        {
          owner:          tx-sender,
          collateral-stx: collateral-ustx,
          debt-pvlt:      pvlt-to-mint,
          opened-at:      stacks-block-height
        }
      )

      ;; Track vault in owner index
      (add-vault-to-owner tx-sender vault-id)

      ;; Update global state
      (var-set next-vault-id (+ vault-id u1))
      (var-set total-supply new-supply)
      (var-set total-collateral (+ (var-get total-collateral) collateral-ustx))

      (ok vault-id)
    )
  )
)

;; Deposit additional STX collateral into an existing vault to improve its health.
(define-public (deposit-collateral (vault-id uint) (collateral-ustx uint))
  (begin
    (try! (assert-not-paused))
    (asserts! (> collateral-ustx u0) ERR-ZERO-AMOUNT)

    (let (
      (vault (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
    )
      (asserts! (is-eq (get owner vault) tx-sender) ERR-NOT-VAULT-OWNER)

      (try! (stx-transfer? collateral-ustx tx-sender (as-contract tx-sender)))

      (map-set vaults
        { vault-id: vault-id }
        (merge vault { collateral-stx: (+ (get collateral-stx vault) collateral-ustx) })
      )
      (var-set total-collateral (+ (var-get total-collateral) collateral-ustx))

      (ok (+ (get collateral-stx vault) collateral-ustx))
    )
  )
)

;; Mint additional PVLT against an existing vault.
;; The vault must remain at or above MIN-COLLATERAL-RATIO after minting.
(define-public (mint-pvlt (vault-id uint) (pvlt-amount uint))
  (begin
    (try! (assert-not-paused))
    (try! (assert-fresh-price))
    (asserts! (> pvlt-amount u0) ERR-ZERO-AMOUNT)

    (let (
      (vault      (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
      (price      (var-get oracle-price))
      (new-debt   (+ (get debt-pvlt vault) pvlt-amount))
      (fee-amount (/ (* pvlt-amount MINT-FEE-BPS) BPS))
      (new-supply (+ (var-get total-supply) pvlt-amount))
      (ratio-bps  (/ (* (get collateral-stx vault) BPS PRECISION)
                     (* new-debt price)))
    )
      (asserts! (is-eq (get owner vault) tx-sender) ERR-NOT-VAULT-OWNER)
      (asserts! (<= new-supply SUPPLY-CAP) ERR-EXCEEDS-SUPPLY-CAP)
      (asserts! (>= ratio-bps MIN-COLLATERAL-RATIO) ERR-BELOW-MIN-COLLAT)

      (try! (ft-mint? pvlt-token pvlt-amount tx-sender))

      (var-set accrued-fees (+ (var-get accrued-fees) fee-amount))

      (map-set vaults
        { vault-id: vault-id }
        (merge vault { debt-pvlt: new-debt })
      )
      (var-set total-supply new-supply)

      (ok new-debt)
    )
  )
)

;; Repay (burn) PVLT to reduce the vault's outstanding debt.
;; Caller may repay up to the full debt amount; excess is ignored.
(define-public (repay-pvlt (vault-id uint) (pvlt-amount uint))
  (begin
    (try! (assert-not-paused))
    (asserts! (> pvlt-amount u0) ERR-ZERO-AMOUNT)

    (let (
      (vault    (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
      (debt     (get debt-pvlt vault))
      (repay    (if (> pvlt-amount debt) debt pvlt-amount))
      (new-debt (- debt repay))
    )
      (asserts! (is-eq (get owner vault) tx-sender) ERR-NOT-VAULT-OWNER)
      (asserts! (>= (ft-get-balance pvlt-token tx-sender) repay) ERR-INSUFFICIENT-BALANCE)

      (try! (ft-burn? pvlt-token repay tx-sender))

      (map-set vaults
        { vault-id: vault-id }
        (merge vault { debt-pvlt: new-debt })
      )
      (var-set total-supply (- (var-get total-supply) repay))

      (ok new-debt)
    )
  )
)

;; Withdraw excess STX collateral from a vault.
;; The vault must remain at or above MIN-COLLATERAL-RATIO after withdrawal.
(define-public (withdraw-collateral (vault-id uint) (withdraw-ustx uint))
  (begin
    (try! (assert-not-paused))
    (try! (assert-fresh-price))
    (asserts! (> withdraw-ustx u0) ERR-ZERO-AMOUNT)

    (let (
      (vault    (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
      (price    (var-get oracle-price))
      (debt     (get debt-pvlt vault))
      (coll     (get collateral-stx vault))
      (new-coll (- coll withdraw-ustx))
    )
      (asserts! (is-eq (get owner vault) tx-sender) ERR-NOT-VAULT-OWNER)
      (asserts! (>= coll withdraw-ustx) ERR-INSUFFICIENT-BALANCE)

      ;; Only enforce ratio when there is outstanding debt
      (if (> debt u0)
        (let ((new-ratio (/ (* new-coll BPS PRECISION) (* debt price))))
          (asserts! (>= new-ratio MIN-COLLATERAL-RATIO) ERR-UNDERCOLLATERALIZED)
        )
        true
      )

      ;; Return STX to vault owner
      (try! (as-contract (stx-transfer? withdraw-ustx tx-sender (get owner vault))))

      (map-set vaults
        { vault-id: vault-id }
        (merge vault { collateral-stx: new-coll })
      )
      (var-set total-collateral (- (var-get total-collateral) withdraw-ustx))

      (ok new-coll)
    )
  )
)

;; Close a vault entirely: burns all outstanding PVLT debt and returns all collateral.
;; Caller must hold sufficient PVLT balance to cover the full debt.
(define-public (close-vault (vault-id uint))
  (begin
    (try! (assert-not-paused))

    (let (
      (vault (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
      (debt  (get debt-pvlt vault))
      (coll  (get collateral-stx vault))
      (owner (get owner vault))
    )
      (asserts! (is-eq owner tx-sender) ERR-NOT-VAULT-OWNER)

      ;; Burn all debt if any exists
      (if (> debt u0)
        (begin
          (asserts! (>= (ft-get-balance pvlt-token tx-sender) debt) ERR-INSUFFICIENT-BALANCE)
          (try! (ft-burn? pvlt-token debt tx-sender))
          (var-set total-supply (- (var-get total-supply) debt))
        )
        true
      )

      ;; Return all collateral to owner
      (if (> coll u0)
        (try! (as-contract (stx-transfer? coll tx-sender owner)))
        true
      )

      ;; Clean up state
      (map-delete vaults { vault-id: vault-id })
      (var-set vault-id-to-remove vault-id)
      (remove-vault-from-owner owner vault-id)
      (var-set total-collateral (- (var-get total-collateral) coll))

      (ok true)
    )
  )
)

;; ============================================================
;; Liquidation
;; ============================================================

;; Liquidate an undercollateralized vault.
;;
;; The liquidator repays the entire PVLT debt of the vault and receives
;; the collateral plus a LIQUIDATION-BONUS (10%). Any residual collateral
;; above the debt value plus bonus is returned to the vault owner.
;;
;; Conditions:
;;   - The vault's collateral ratio must be below LIQUIDATION-RATIO (120%).
;;   - The liquidator must hold >= debt PVLT tokens.
(define-public (liquidate (vault-id uint))
  (begin
    (try! (assert-not-paused))
    (try! (assert-fresh-price))

    (let (
      (vault        (unwrap! (map-get? vaults { vault-id: vault-id }) ERR-VAULT-NOT-FOUND))
      (price        (var-get oracle-price))
      (debt         (get debt-pvlt vault))
      (coll         (get collateral-stx vault))
      (vault-owner  (get owner vault))
      ;; Debt value in uSTX
      (debt-value-ustx   (/ (* debt price) PRECISION))
      ;; Liquidator payout includes the bonus: debt_value * (100% + 10%)
      (payout-ustx       (/ (* debt-value-ustx (+ BPS LIQUIDATION-BONUS)) BPS))
      ;; Clamp payout to available collateral
      (actual-payout     (if (> payout-ustx coll) coll payout-ustx))
      ;; Residual collateral returned to vault owner
      (residual-coll     (- coll actual-payout))
    )
      ;; Must be below liquidation threshold
      (asserts! (is-vault-liquidatable vault-id) ERR-SAFE-VAULT)
      ;; Liquidator must hold enough PVLT to cover the debt
      (asserts! (>= (ft-get-balance pvlt-token tx-sender) debt) ERR-INSUFFICIENT-BALANCE)

      ;; Burn liquidator's PVLT (repays the debt)
      (try! (ft-burn? pvlt-token debt tx-sender))

      ;; Pay liquidator the seized collateral (debt value + bonus)
      (try! (as-contract (stx-transfer? actual-payout tx-sender tx-sender)))

      ;; Return residual collateral to the vault owner if any
      (if (> residual-coll u0)
        (try! (as-contract (stx-transfer? residual-coll tx-sender vault-owner)))
        true
      )

      ;; Remove vault record and update globals
      (map-delete vaults { vault-id: vault-id })
      (var-set vault-id-to-remove vault-id)
      (remove-vault-from-owner vault-owner vault-id)
      (var-set total-supply (- (var-get total-supply) debt))
      (var-set total-collateral (- (var-get total-collateral) coll))

      (ok {
        debt-burned:       debt,
        collateral-seized: actual-payout,
        residual-returned: residual-coll
      })
    )
  )
)

;; ============================================================
;; SIP-010 Token Transfer
;; ============================================================

;; Transfer PVLT tokens between principals (SIP-010 compliant).
(define-public (transfer
  (amount    uint)
  (sender    principal)
  (recipient principal)
  (memo      (optional (buff 34)))
)
  (begin
    (try! (assert-not-paused))
    (asserts! (is-eq tx-sender sender) ERR-NOT-VAULT-OWNER)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)
    (try! (ft-transfer? pvlt-token amount sender recipient))
    (match memo m (begin (print m) true) true)
    (ok true)
  )
)
