;; Quantum Vault - Advanced Multi-Signature Time-Locked Treasury
;; A production-ready smart contract for secure fund management on Stacks blockchain

;; Constants
(define-constant contract-owner tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-INVALID-PARAMS (err u101))
(define-constant ERR-ALREADY-EXISTS (err u102))
(define-constant ERR-NOT-FOUND (err u103))
(define-constant ERR-INSUFFICIENT-BALANCE (err u104))
(define-constant ERR-PAUSED (err u105))
(define-constant ERR-THRESHOLD-NOT-MET (err u106))
(define-constant ERR-EXPIRED (err u107))
(define-constant ERR-ALREADY-EXECUTED (err u108))
(define-constant ERR-VESTING-LOCKED (err u109))
(define-constant ERR-ALREADY-CLAIMED (err u110))
(define-constant ERR-COOLDOWN-ACTIVE (err u111))

;; Data Variables
(define-data-var vault-initialized bool false)
(define-data-var is-paused bool false)
(define-data-var guardian-threshold uint u2)
(define-data-var transaction-nonce uint u0)
(define-data-var minimum-balance uint u1000000) ;; 1 STX minimum
(define-data-var withdrawal-cooldown uint u144) ;; ~24 hours in blocks

;; Data Maps
(define-map guardians principal bool)
(define-map guardian-count principal uint)

(define-map vesting-schedules
  principal
  {
    total-amount: uint,
    start-time: uint,
    cliff-duration: uint,
    vesting-duration: uint,
    claimed-amount: uint,
    revoked: bool
  }
)

(define-map pending-transactions
  uint
  {
    proposer: principal,
    recipient: principal,
    amount: uint,
    approvals: uint,
    executed: bool,
    cancelled: bool,
    created-at: uint,
    expires-at: uint
  }
)

(define-map transaction-approvals
  { tx-id: uint, guardian: principal }
  bool
)

(define-map last-withdrawal-block principal uint)

;; Private Functions

(define-private (is-guardian (account principal))
  (default-to false (map-get? guardians account))
)

(define-private (is-contract-owner (account principal))
  (is-eq account contract-owner)
)

(define-private (check-paused)
  (if (var-get is-paused)
    ERR-PAUSED
    (ok true)
  )
)

(define-private (increment-nonce)
  (let ((current-nonce (var-get transaction-nonce)))
    (var-set transaction-nonce (+ current-nonce u1))
    current-nonce
  )
)

(define-private (calculate-vested (schedule {total-amount: uint, start-time: uint, cliff-duration: uint, vesting-duration: uint, claimed-amount: uint, revoked: bool}))
  (let
    (
      (current-time stacks-block-height)
      (cliff-end (+ (get start-time schedule) (get cliff-duration schedule)))
      (vesting-end (+ (get start-time schedule) (get vesting-duration schedule)))
    )
    (if (< current-time cliff-end)
      u0
      (if (>= current-time vesting-end)
        (get total-amount schedule)
        (let
          (
            (time-elapsed (- current-time cliff-end))
            (vesting-period (- vesting-end cliff-end))
            (vested-amount (/ (* (get total-amount schedule) time-elapsed) vesting-period))
          )
          vested-amount
        )
      )
    )
  )
)

;; Public Functions - Administrative

(define-public (initialize (initial-threshold uint))
  (begin
    (asserts! (not (var-get vault-initialized)) ERR-ALREADY-EXISTS)
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (and (> initial-threshold u0) (<= initial-threshold u10)) ERR-INVALID-PARAMS)
    
    (var-set vault-initialized true)
    (var-set guardian-threshold initial-threshold)
    (map-set guardians contract-owner true)
    (ok true)
  )
)

(define-public (add-guardian (new-guardian principal))
  (begin
    (asserts! (var-get vault-initialized) ERR-NOT-FOUND)
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-guardian new-guardian)) ERR-ALREADY-EXISTS)
    (try! (check-paused))
    
    (map-set guardians new-guardian true)
    (ok true)
  )
)

(define-public (remove-guardian (guardian principal))
  (begin
    (asserts! (var-get vault-initialized) ERR-NOT-FOUND)
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (is-guardian guardian) ERR-NOT-FOUND)
    (asserts! (not (is-eq guardian contract-owner)) ERR-INVALID-PARAMS)
    (try! (check-paused))
    
    (map-delete guardians guardian)
    (ok true)
  )
)

(define-public (update-threshold (new-threshold uint))
  (begin
    (asserts! (var-get vault-initialized) ERR-NOT-FOUND)
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (and (> new-threshold u0) (<= new-threshold u10)) ERR-INVALID-PARAMS)
    (try! (check-paused))
    
    (var-set guardian-threshold new-threshold)
    (ok true)
  )
)

(define-public (toggle-pause)
  (begin
    (asserts! (var-get vault-initialized) ERR-NOT-FOUND)
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    
    (var-set is-paused (not (var-get is-paused)))
    (ok (var-get is-paused))
  )
)

;; Public Functions - Vesting

(define-public (create-vesting-schedule 
  (beneficiary principal) 
  (total-amount uint) 
  (cliff-duration uint) 
  (vesting-duration uint))
  (begin
    (asserts! (var-get vault-initialized) ERR-NOT-FOUND)
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> total-amount u0) ERR-INVALID-PARAMS)
    (asserts! (<= cliff-duration vesting-duration) ERR-INVALID-PARAMS)
    (asserts! (is-none (map-get? vesting-schedules beneficiary)) ERR-ALREADY-EXISTS)
    (try! (check-paused))
    
    (map-set vesting-schedules beneficiary {
      total-amount: total-amount,
      start-time: stacks-block-height,
      cliff-duration: cliff-duration,
      vesting-duration: vesting-duration,
      claimed-amount: u0,
      revoked: false
    })
    (ok true)
  )
)

(define-public (claim-vested-tokens)
  (let
    (
      (schedule (unwrap! (map-get? vesting-schedules tx-sender) ERR-NOT-FOUND))
      (vested-amount (calculate-vested schedule))
      (claimable (- vested-amount (get claimed-amount schedule)))
    )
    (asserts! (var-get vault-initialized) ERR-NOT-FOUND)
    (asserts! (not (get revoked schedule)) ERR-NOT-FOUND)
    (asserts! (> claimable u0) ERR-VESTING-LOCKED)
    (asserts! (>= (stx-get-balance (as-contract tx-sender)) claimable) ERR-INSUFFICIENT-BALANCE)
    (try! (check-paused))
    
    (try! (as-contract (stx-transfer? claimable tx-sender tx-sender)))
    (map-set vesting-schedules tx-sender (merge schedule { claimed-amount: vested-amount }))
    (ok claimable)
  )
)

(define-public (revoke-vesting (beneficiary principal))
  (let
    (
      (schedule (unwrap! (map-get? vesting-schedules beneficiary) ERR-NOT-FOUND))
    )
    (asserts! (var-get vault-initialized) ERR-NOT-FOUND)
    (asserts! (is-contract-owner tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (get revoked schedule)) ERR-ALREADY-EXECUTED)
    (try! (check-paused))
    
    (map-set vesting-schedules beneficiary (merge schedule { revoked: true }))
    (ok true)
  )
)

;; Public Functions - Transactions

(define-public (propose-transaction (recipient principal) (amount uint))
  (let
    (
      (tx-id (increment-nonce))
      (expiry (+ stacks-block-height u1440)) ;; ~10 days
    )
    (asserts! (var-get vault-initialized) ERR-NOT-FOUND)
    (asserts! (is-guardian tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> amount u0) ERR-INVALID-PARAMS)
    (asserts! (>= (stx-get-balance (as-contract tx-sender)) amount) ERR-INSUFFICIENT-BALANCE)
    (try! (check-paused))
    
    (map-set pending-transactions tx-id {
      proposer: tx-sender,
      recipient: recipient,
      amount: amount,
      approvals: u1,
      executed: false,
      cancelled: false,
      created-at: stacks-block-height,
      expires-at: expiry
    })
    (map-set transaction-approvals { tx-id: tx-id, guardian: tx-sender } true)
    (ok tx-id)
  )
)

(define-public (approve-transaction (tx-id uint))
  (let
    (
      (tx-data (unwrap! (map-get? pending-transactions tx-id) ERR-NOT-FOUND))
      (already-approved (default-to false (map-get? transaction-approvals { tx-id: tx-id, guardian: tx-sender })))
    )
    (asserts! (var-get vault-initialized) ERR-NOT-FOUND)
    (asserts! (is-guardian tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not already-approved) ERR-ALREADY-EXISTS)
    (asserts! (not (get executed tx-data)) ERR-ALREADY-EXECUTED)
    (asserts! (not (get cancelled tx-data)) ERR-NOT-FOUND)
    (asserts! (<= stacks-block-height (get expires-at tx-data)) ERR-EXPIRED)
    (try! (check-paused))
    
    (map-set transaction-approvals { tx-id: tx-id, guardian: tx-sender } true)
    (map-set pending-transactions tx-id (merge tx-data { approvals: (+ (get approvals tx-data) u1) }))
    (ok true)
  )
)

(define-public (execute-transaction (tx-id uint))
  (let
    (
      (tx-data (unwrap! (map-get? pending-transactions tx-id) ERR-NOT-FOUND))
      (last-withdrawal (default-to u0 (map-get? last-withdrawal-block (get recipient tx-data))))
    )
    (asserts! (var-get vault-initialized) ERR-NOT-FOUND)
    (asserts! (is-guardian tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (not (get executed tx-data)) ERR-ALREADY-EXECUTED)
    (asserts! (not (get cancelled tx-data)) ERR-NOT-FOUND)
    (asserts! (<= stacks-block-height (get expires-at tx-data)) ERR-EXPIRED)
    (asserts! (>= (get approvals tx-data) (var-get guardian-threshold)) ERR-THRESHOLD-NOT-MET)
    (asserts! (>= (stx-get-balance (as-contract tx-sender)) (get amount tx-data)) ERR-INSUFFICIENT-BALANCE)
    (asserts! (>= (- stacks-block-height last-withdrawal) (var-get withdrawal-cooldown)) ERR-COOLDOWN-ACTIVE)
    (try! (check-paused))
    
    (try! (as-contract (stx-transfer? (get amount tx-data) tx-sender (get recipient tx-data))))
    (map-set pending-transactions tx-id (merge tx-data { executed: true }))
    (map-set last-withdrawal-block (get recipient tx-data) stacks-block-height)
    (ok true)
  )
)

(define-public (cancel-transaction (tx-id uint))
  (let
    (
      (tx-data (unwrap! (map-get? pending-transactions tx-id) ERR-NOT-FOUND))
    )
    (asserts! (var-get vault-initialized) ERR-NOT-FOUND)
    (asserts! (or (is-contract-owner tx-sender) (is-eq tx-sender (get proposer tx-data))) ERR-NOT-AUTHORIZED)
    (asserts! (not (get executed tx-data)) ERR-ALREADY-EXECUTED)
    (asserts! (not (get cancelled tx-data)) ERR-ALREADY-EXECUTED)
    (try! (check-paused))
    
    (map-set pending-transactions tx-id (merge tx-data { cancelled: true }))
    (ok true)
  )
)

;; Public Functions - Deposits

(define-public (deposit (amount uint))
  (begin
    (asserts! (var-get vault-initialized) ERR-NOT-FOUND)
    (asserts! (> amount u0) ERR-INVALID-PARAMS)
    (try! (check-paused))
    
    (stx-transfer? amount tx-sender (as-contract tx-sender))
  )
)

;; Read-Only Functions

(define-read-only (get-vesting-info (beneficiary principal))
  (map-get? vesting-schedules beneficiary)
)

(define-read-only (calculate-vested-amount (beneficiary principal))
  (let
    (
      (schedule (unwrap! (map-get? vesting-schedules beneficiary) ERR-NOT-FOUND))
    )
    (ok (calculate-vested schedule))
  )
)

(define-read-only (get-claimable-amount (beneficiary principal))
  (let
    (
      (schedule (unwrap! (map-get? vesting-schedules beneficiary) ERR-NOT-FOUND))
      (vested-amount (calculate-vested schedule))
    )
    (ok (- vested-amount (get claimed-amount schedule)))
  )
)

(define-read-only (get-transaction-details (tx-id uint))
  (map-get? pending-transactions tx-id)
)

(define-read-only (has-approved (tx-id uint) (guardian principal))
  (default-to false (map-get? transaction-approvals { tx-id: tx-id, guardian: guardian }))
)

(define-read-only (is-guardian-active (account principal))
  (is-guardian account)
)

(define-read-only (get-vault-balance)
  (ok (stx-get-balance (as-contract tx-sender)))
)

(define-read-only (get-threshold)
  (ok (var-get guardian-threshold))
)

(define-read-only (get-pause-status)
  (ok (var-get is-paused))
)

(define-read-only (get-initialization-status)
  (ok (var-get vault-initialized))
)