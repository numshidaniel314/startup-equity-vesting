;; Startup Equity Vesting Contract
;; Manages tokenized equity distribution with milestone and time-based vesting

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-invalid-amount (err u105))
(define-constant err-invalid-parameters (err u106))
(define-constant err-vesting-not-started (err u107))
(define-constant err-cliff-not-reached (err u108))
(define-constant err-no-vested-tokens (err u109))
(define-constant err-already-claimed (err u110))
(define-constant err-milestone-incomplete (err u111))
(define-constant err-invalid-schedule (err u112))
(define-constant err-pool-depleted (err u113))

;; Data Variables
(define-data-var total-equity-pool uint u0)
(define-data-var allocated-equity uint u0)
(define-data-var next-vesting-id uint u1)
(define-data-var next-milestone-id uint u1)
(define-data-var contract-initialized bool false)

;; Data Maps
(define-map administrators principal bool)

(define-map vesting-schedules
  { stakeholder: principal }
  {
    vesting-id: uint,
    total-amount: uint,
    claimed-amount: uint,
    start-block: uint,
    cliff-duration: uint,
    vesting-duration: uint,
    milestone-ids: (list 10 uint),
    is-active: bool,
    created-at: uint
  }
)

(define-map stakeholder-balances
  { stakeholder: principal }
  {
    vested-balance: uint,
    unvested-balance: uint,
    total-allocated: uint
  }
)

(define-map milestones
  { milestone-id: uint }
  {
    name: (string-ascii 50),
    description: (string-ascii 200),
    equity-reward: uint,
    is-completed: bool,
    completed-at: (optional uint),
    verified-by: (optional principal),
    target-value: uint,
    created-at: uint
  }
)

(define-map milestone-stakeholders
  { milestone-id: uint, stakeholder: principal }
  { eligible: bool, claimed: bool }
)

(define-map vesting-claims
  { stakeholder: principal, claim-id: uint }
  {
    amount: uint,
    claimed-at: uint,
    claim-type: (string-ascii 20)
  }
)

(define-map stakeholder-claim-count
  { stakeholder: principal }
  { count: uint }
)

;; Private Functions
(define-private (is-administrator (account principal))
  (or 
    (is-eq account contract-owner)
    (default-to false (map-get? administrators account))
  )
)

(define-private (calculate-time-based-vesting 
  (total-amount uint)
  (start-block uint)
  (cliff-duration uint)
  (vesting-duration uint)
  (current-block uint)
)
  (let
    (
      (blocks-elapsed (- current-block start-block))
      (cliff-block (+ start-block cliff-duration))
      (vesting-end (+ start-block vesting-duration))
    )
    (if (< current-block cliff-block)
      u0
      (if (>= current-block vesting-end)
        total-amount
        (/ (* total-amount blocks-elapsed) vesting-duration)
      )
    )
  )
)

(define-private (calculate-milestone-vesting
  (stakeholder principal)
  (milestone-ids (list 10 uint))
)
  (fold + 
    (map get-milestone-reward-for-stakeholder milestone-ids)
    u0
  )
)

(define-private (get-milestone-reward-for-stakeholder (milestone-id uint))
  (let
    (
      (milestone-data (map-get? milestones { milestone-id: milestone-id }))
      (stakeholder-eligibility (map-get? milestone-stakeholders 
        { milestone-id: milestone-id, stakeholder: tx-sender }))
    )
    (if (and 
          (is-some milestone-data)
          (is-some stakeholder-eligibility)
          (get is-completed (unwrap-panic milestone-data))
          (get eligible (unwrap-panic stakeholder-eligibility))
          (not (get claimed (unwrap-panic stakeholder-eligibility)))
        )
      (get equity-reward (unwrap-panic milestone-data))
      u0
    )
  )
)

(define-private (mark-milestone-claimed
  (stakeholder principal)
  (milestone-id uint)
)
  (map-set milestone-stakeholders
    { milestone-id: milestone-id, stakeholder: stakeholder }
    { eligible: true, claimed: true }
  )
)

(define-private (record-claim
  (stakeholder principal)
  (amount uint)
  (claim-type (string-ascii 20))
  (claim-block uint)
)
  (let
    (
      (claim-count-data (default-to { count: u0 } 
        (map-get? stakeholder-claim-count { stakeholder: stakeholder })))
      (new-count (+ (get count claim-count-data) u1))
    )
    (map-set vesting-claims
      { stakeholder: stakeholder, claim-id: new-count }
      {
        amount: amount,
        claimed-at: claim-block,
        claim-type: claim-type
      }
    )
    (map-set stakeholder-claim-count
      { stakeholder: stakeholder }
      { count: new-count }
    )
    (ok true)
  )
)

;; Public Functions - Administrative
(define-public (initialize-contract (total-equity uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (var-get contract-initialized)) err-already-exists)
    (asserts! (> total-equity u0) err-invalid-amount)
    (var-set total-equity-pool total-equity)
    (var-set contract-initialized true)
    (map-set administrators contract-owner true)
    (ok true)
  )
)

(define-public (add-administrator (admin principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set administrators admin true)
    (ok true)
  )
)

(define-public (remove-administrator (admin principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (is-eq admin contract-owner)) err-unauthorized)
    (map-set administrators admin false)
    (ok true)
  )
)

(define-public (create-vesting-schedule
  (stakeholder principal)
  (total-amount uint)
  (start-block uint)
  (cliff-duration uint)
  (vesting-duration uint)
  (milestone-ids (list 10 uint))
)
  (let
    (
      (current-allocated (var-get allocated-equity))
      (new-allocated (+ current-allocated total-amount))
      (vesting-id (var-get next-vesting-id))
    )
    (asserts! (is-administrator tx-sender) err-unauthorized)
    (asserts! (> total-amount u0) err-invalid-amount)
    (asserts! (> vesting-duration cliff-duration) err-invalid-parameters)
    (asserts! (<= new-allocated (var-get total-equity-pool)) err-pool-depleted)
    (asserts! (is-none (map-get? vesting-schedules { stakeholder: stakeholder })) 
      err-already-exists)
    
    (map-set vesting-schedules
      { stakeholder: stakeholder }
      {
        vesting-id: vesting-id,
        total-amount: total-amount,
        claimed-amount: u0,
        start-block: start-block,
        cliff-duration: cliff-duration,
        vesting-duration: vesting-duration,
        milestone-ids: milestone-ids,
        is-active: true,
        created-at: stacks-block-height
      }
    )
    
    (map-set stakeholder-balances
      { stakeholder: stakeholder }
      {
        vested-balance: u0,
        unvested-balance: total-amount,
        total-allocated: total-amount
      }
    )
    
    (var-set allocated-equity new-allocated)
    (var-set next-vesting-id (+ vesting-id u1))
    (ok vesting-id)
  )
)

(define-public (create-milestone
  (name (string-ascii 50))
  (description (string-ascii 200))
  (equity-reward uint)
  (target-value uint)
  (eligible-stakeholders (list 20 principal))
)
  (let
    (
      (milestone-id (var-get next-milestone-id))
    )
    (asserts! (is-administrator tx-sender) err-unauthorized)
    (asserts! (> equity-reward u0) err-invalid-amount)
    
    (map-set milestones
      { milestone-id: milestone-id }
      {
        name: name,
        description: description,
        equity-reward: equity-reward,
        is-completed: false,
        completed-at: none,
        verified-by: none,
        target-value: target-value,
        created-at: stacks-block-height
      }
    )
    
    (map register-stakeholder-for-milestone eligible-stakeholders)
    
    (var-set next-milestone-id (+ milestone-id u1))
    (ok milestone-id)
  )
)

(define-private (register-stakeholder-for-milestone (stakeholder principal))
  (let
    (
      (milestone-id (- (var-get next-milestone-id) u1))
    )
    (map-set milestone-stakeholders
      { milestone-id: milestone-id, stakeholder: stakeholder }
      { eligible: true, claimed: false }
    )
  )
)

(define-public (verify-milestone (milestone-id uint))
  (let
    (
      (milestone-data (unwrap! (map-get? milestones { milestone-id: milestone-id }) 
        err-not-found))
    )
    (asserts! (is-administrator tx-sender) err-unauthorized)
    (asserts! (not (get is-completed milestone-data)) err-already-claimed)
    
    (map-set milestones
      { milestone-id: milestone-id }
      (merge milestone-data {
        is-completed: true,
        completed-at: (some stacks-block-height),
        verified-by: (some tx-sender)
      })
    )
    (ok true)
  )
)

;; Public Functions - Stakeholder
(define-public (claim-vested-equity)
  (let
    (
      (schedule (unwrap! (map-get? vesting-schedules { stakeholder: tx-sender }) 
        err-not-found))
      (balance (unwrap! (map-get? stakeholder-balances { stakeholder: tx-sender }) 
        err-not-found))
      (time-vested (calculate-time-based-vesting
        (get total-amount schedule)
        (get start-block schedule)
        (get cliff-duration schedule)
        (get vesting-duration schedule)
        stacks-block-height
      ))
      (milestone-vested (calculate-milestone-vesting 
        tx-sender 
        (get milestone-ids schedule)))
      (total-vested (+ time-vested milestone-vested))
      (claimable-amount (- total-vested (get claimed-amount schedule)))
    )
    (asserts! (get is-active schedule) err-invalid-schedule)
    (asserts! (>= stacks-block-height (+ (get start-block schedule) (get cliff-duration schedule))) 
      err-cliff-not-reached)
    (asserts! (> claimable-amount u0) err-no-vested-tokens)
    
    (map-set vesting-schedules
      { stakeholder: tx-sender }
      (merge schedule {
        claimed-amount: (+ (get claimed-amount schedule) claimable-amount)
      })
    )
    
    (map-set stakeholder-balances
      { stakeholder: tx-sender }
      {
        vested-balance: (+ (get vested-balance balance) claimable-amount),
        unvested-balance: (- (get unvested-balance balance) claimable-amount),
        total-allocated: (get total-allocated balance)
      }
    )
    
    (unwrap! (record-claim tx-sender claimable-amount "vesting-claim" stacks-block-height) err-invalid-parameters)
    (ok claimable-amount)
  )
)

(define-public (claim-milestone-reward (milestone-id uint))
  (let
    (
      (milestone-data (unwrap! (map-get? milestones { milestone-id: milestone-id }) 
        err-not-found))
      (stakeholder-data (unwrap! (map-get? milestone-stakeholders 
        { milestone-id: milestone-id, stakeholder: tx-sender }) err-not-found))
      (balance (unwrap! (map-get? stakeholder-balances { stakeholder: tx-sender }) 
        err-not-found))
    )
    (asserts! (get is-completed milestone-data) err-milestone-incomplete)
    (asserts! (get eligible stakeholder-data) err-unauthorized)
    (asserts! (not (get claimed stakeholder-data)) err-already-claimed)
    
    (mark-milestone-claimed tx-sender milestone-id)
    
    (map-set stakeholder-balances
      { stakeholder: tx-sender }
      {
        vested-balance: (+ (get vested-balance balance) (get equity-reward milestone-data)),
        unvested-balance: (get unvested-balance balance),
        total-allocated: (+ (get total-allocated balance) (get equity-reward milestone-data))
      }
    )
    
    (unwrap! (record-claim tx-sender (get equity-reward milestone-data) "milestone-reward" stacks-block-height) err-invalid-parameters)
    (ok (get equity-reward milestone-data))
  )
)

;; Read-Only Functions
(define-read-only (get-vesting-schedule (stakeholder principal))
  (map-get? vesting-schedules { stakeholder: stakeholder })
)

(define-read-only (get-stakeholder-balance (stakeholder principal))
  (map-get? stakeholder-balances { stakeholder: stakeholder })
)

(define-read-only (get-milestone (milestone-id uint))
  (map-get? milestones { milestone-id: milestone-id })
)

(define-read-only (get-milestone-eligibility (milestone-id uint) (stakeholder principal))
  (map-get? milestone-stakeholders { milestone-id: milestone-id, stakeholder: stakeholder })
)

(define-read-only (get-total-equity-pool)
  (var-get total-equity-pool)
)

(define-read-only (get-allocated-equity)
  (var-get allocated-equity)
)

(define-read-only (get-available-equity)
  (- (var-get total-equity-pool) (var-get allocated-equity))
)

(define-read-only (is-admin (account principal))
  (is-administrator account)
)

(define-read-only (calculate-current-vested-amount (stakeholder principal))
  (match (map-get? vesting-schedules { stakeholder: stakeholder })
    schedule
      (let
        (
          (time-vested (calculate-time-based-vesting
            (get total-amount schedule)
            (get start-block schedule)
            (get cliff-duration schedule)
            (get vesting-duration schedule)
            stacks-block-height
          ))
          (milestone-vested (calculate-milestone-vesting 
            stakeholder 
            (get milestone-ids schedule)))
        )
        (ok (+ time-vested milestone-vested))
      )
    err-not-found
  )
)

(define-read-only (get-claim-history (stakeholder principal) (claim-id uint))
  (map-get? vesting-claims { stakeholder: stakeholder, claim-id: claim-id })
)

(define-read-only (get-total-claims (stakeholder principal))
  (default-to { count: u0 } (map-get? stakeholder-claim-count { stakeholder: stakeholder }))
)

(define-read-only (get-contract-info)
  (ok {
    total-equity: (var-get total-equity-pool),
    allocated-equity: (var-get allocated-equity),
    available-equity: (- (var-get total-equity-pool) (var-get allocated-equity)),
    next-vesting-id: (var-get next-vesting-id),
    next-milestone-id: (var-get next-milestone-id),
    initialized: (var-get contract-initialized)
  })
)

