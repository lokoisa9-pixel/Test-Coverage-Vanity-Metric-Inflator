;; flaky-test-skip-accumulation.clar
;; A smart contract that manages the accumulation of skipped tests
;; Tracks tests marked as .skip because fixing them is harder than ignoring

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-skip-not-found (err u201))
(define-constant err-skip-already-exists (err u202))
(define-constant err-invalid-reason (err u203))
(define-constant err-unauthorized (err u204))
(define-constant err-invalid-priority (err u205))
(define-constant err-contract-paused (err u206))
(define-constant err-invalid-parameters (err u207))

;; Skip priority levels
(define-constant priority-low u1)
(define-constant priority-medium u2)
(define-constant priority-high u3)
(define-constant priority-critical u4)

;; Data Variables
(define-data-var total-skipped-tests uint u0)
(define-data-var total-technical-debt uint u0)
(define-data-var contract-active bool true)
(define-data-var max-skip-duration uint u10000) ;; blocks

;; Data Maps
(define-map skipped-tests
  { skip-id: uint }
  {
    test-name: (string-ascii 100),
    skipper: principal,
    skip-reason: (string-ascii 200),
    skipped-at: uint,
    priority: uint,
    is-resolved: bool,
    resolved-at: (optional uint),
    debt-score: uint
  }
)

(define-map user-skip-records
  { user: principal }
  {
    total-skips: uint,
    resolved-skips: uint,
    pending-skips: uint,
    debt-contribution: uint
  }
)

(define-map skip-justifications
  { skip-id: uint }
  {
    justification: (string-ascii 300),
    approved-by: (optional principal),
    approval-timestamp: (optional uint),
    is-valid: bool
  }
)

(define-map technical-debt-metrics
  { metric-id: uint }
  {
    total-debt: uint,
    resolved-debt: uint,
    pending-debt: uint,
    calculated-at: uint,
    reporter: principal
  }
)

;; Private Functions
(define-private (is-contract-owner)
  (is-eq tx-sender contract-owner)
)

(define-private (is-valid-priority (priority uint))
  (and (>= priority priority-low) (<= priority priority-critical))
)

(define-private (calculate-debt-score (priority uint) (duration uint))
  (* priority (/ duration u100))
)

(define-private (is-reason-valid (reason (string-ascii 200)))
  (> (len reason) u10)
)

;; Read-only Functions
(define-read-only (get-total-skipped-tests)
  (ok (var-get total-skipped-tests))
)

(define-read-only (get-total-technical-debt)
  (ok (var-get total-technical-debt))
)

(define-read-only (get-contract-status)
  (ok (var-get contract-active))
)

(define-read-only (get-max-skip-duration)
  (ok (var-get max-skip-duration))
)

(define-read-only (get-skip-details (skip-id uint))
  (ok (map-get? skipped-tests { skip-id: skip-id }))
)

(define-read-only (get-user-skip-record (user principal))
  (ok (map-get? user-skip-records { user: user }))
)

(define-read-only (get-skip-justification (skip-id uint))
  (ok (map-get? skip-justifications { skip-id: skip-id }))
)

(define-read-only (get-debt-metrics (metric-id uint))
  (ok (map-get? technical-debt-metrics { metric-id: metric-id }))
)

(define-read-only (calculate-skip-age (skip-id uint))
  (match (map-get? skipped-tests { skip-id: skip-id })
    skip-data
      (ok (- stacks-block-height (get skipped-at skip-data)))
    err-skip-not-found
  )
)

(define-read-only (is-skip-overdue (skip-id uint))
  (match (map-get? skipped-tests { skip-id: skip-id })
    skip-data
      (ok (> (- stacks-block-height (get skipped-at skip-data)) (var-get max-skip-duration)))
    err-skip-not-found
  )
)

;; Public Functions
(define-public (register-skipped-test
  (skip-id uint)
  (test-name (string-ascii 100))
  (skip-reason (string-ascii 200))
  (priority uint)
)
  (begin
    (asserts! (var-get contract-active) err-contract-paused)
    (asserts! (is-none (map-get? skipped-tests { skip-id: skip-id })) err-skip-already-exists)
    (asserts! (is-valid-priority priority) err-invalid-priority)
    (asserts! (is-reason-valid skip-reason) err-invalid-reason)
    
    ;; Register the skip
    (map-set skipped-tests
      { skip-id: skip-id }
      {
        test-name: test-name,
        skipper: tx-sender,
        skip-reason: skip-reason,
        skipped-at: stacks-block-height,
        priority: priority,
        is-resolved: false,
        resolved-at: none,
        debt-score: (calculate-debt-score priority u0)
      }
    )
    
    ;; Update totals
    (var-set total-skipped-tests (+ (var-get total-skipped-tests) u1))
    (var-set total-technical-debt (+ (var-get total-technical-debt) priority))
    
    ;; Update user records
    (match (map-get? user-skip-records { user: tx-sender })
      existing-record
        (map-set user-skip-records
          { user: tx-sender }
          {
            total-skips: (+ (get total-skips existing-record) u1),
            resolved-skips: (get resolved-skips existing-record),
            pending-skips: (+ (get pending-skips existing-record) u1),
            debt-contribution: (+ (get debt-contribution existing-record) priority)
          }
        )
      ;; First skip for this user
      (map-set user-skip-records
        { user: tx-sender }
        {
          total-skips: u1,
          resolved-skips: u0,
          pending-skips: u1,
          debt-contribution: priority
        }
      )
    )
    
    (ok skip-id)
  )
)

(define-public (resolve-skipped-test (skip-id uint))
  (let
    (
      (skip-data (unwrap! (map-get? skipped-tests { skip-id: skip-id }) err-skip-not-found))
    )
    (asserts! (is-eq tx-sender (get skipper skip-data)) err-unauthorized)
    (asserts! (not (get is-resolved skip-data)) err-invalid-parameters)
    
    ;; Update skip record
    (map-set skipped-tests
      { skip-id: skip-id }
      (merge skip-data {
        is-resolved: true,
        resolved-at: (some stacks-block-height)
      })
    )
    
    ;; Update user records
    (unwrap! (match (map-get? user-skip-records { user: tx-sender })
      user-record
        (ok (map-set user-skip-records
          { user: tx-sender }
          {
            total-skips: (get total-skips user-record),
            resolved-skips: (+ (get resolved-skips user-record) u1),
            pending-skips: (- (get pending-skips user-record) u1),
            debt-contribution: (- (get debt-contribution user-record) (get priority skip-data))
          }
        ))
      (err err-skip-not-found)
    ) err-skip-not-found)
    
    ;; Update technical debt
    (var-set total-technical-debt (- (var-get total-technical-debt) (get priority skip-data)))
    
    (ok true)
  )
)

(define-public (add-skip-justification
  (skip-id uint)
  (justification (string-ascii 300))
)
  (let
    (
      (skip-data (unwrap! (map-get? skipped-tests { skip-id: skip-id }) err-skip-not-found))
    )
    (asserts! (is-eq tx-sender (get skipper skip-data)) err-unauthorized)
    (asserts! (> (len justification) u20) err-invalid-reason)
    
    (map-set skip-justifications
      { skip-id: skip-id }
      {
        justification: justification,
        approved-by: none,
        approval-timestamp: none,
        is-valid: false
      }
    )
    
    (ok true)
  )
)

(define-public (approve-justification (skip-id uint))
  (let
    (
      (justification-data (unwrap! (map-get? skip-justifications { skip-id: skip-id }) err-skip-not-found))
    )
    (asserts! (is-contract-owner) err-owner-only)
    
    (map-set skip-justifications
      { skip-id: skip-id }
      (merge justification-data {
        approved-by: (some tx-sender),
        approval-timestamp: (some stacks-block-height),
        is-valid: true
      })
    )
    
    (ok true)
  )
)

(define-public (record-debt-metrics
  (metric-id uint)
  (total-debt uint)
  (resolved-debt uint)
  (pending-debt uint)
)
  (begin
    (asserts! (var-get contract-active) err-contract-paused)
    (asserts! (>= total-debt (+ resolved-debt pending-debt)) err-invalid-parameters)
    
    (map-set technical-debt-metrics
      { metric-id: metric-id }
      {
        total-debt: total-debt,
        resolved-debt: resolved-debt,
        pending-debt: pending-debt,
        calculated-at: stacks-block-height,
        reporter: tx-sender
      }
    )
    
    (ok metric-id)
  )
)

;; Admin Functions
(define-public (toggle-contract (active bool))
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (var-set contract-active active)
    (ok active)
  )
)

(define-public (set-max-skip-duration (duration uint))
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (asserts! (> duration u0) err-invalid-parameters)
    (var-set max-skip-duration duration)
    (ok duration)
  )
)

(define-public (reset-debt-counter)
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (var-set total-technical-debt u0)
    (ok true)
  )
)

;; title: flaky-test-skip-accumulation
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

