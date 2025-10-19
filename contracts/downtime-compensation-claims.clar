;; Downtime Compensation Claims
;; Automated payouts for production losses due to equipment failures and maintenance downtime

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u401))
(define-constant ERR_CLAIM_NOT_FOUND (err u404))
(define-constant ERR_POLICY_NOT_FOUND (err u405))
(define-constant ERR_INVALID_CLAIM_DATA (err u400))
(define-constant ERR_CLAIM_ALREADY_PROCESSED (err u409))
(define-constant ERR_INSUFFICIENT_FUNDS (err u402))
(define-constant ERR_EQUIPMENT_NOT_COVERED (err u406))
(define-constant ERR_POLICY_EXPIRED (err u407))
(define-constant ERR_INVALID_DOWNTIME_DURATION (err u408))
(define-constant ERR_CLAIM_UNDER_REVIEW (err u411))

;; Claim status constants
(define-constant CLAIM_STATUS_PENDING u1)
(define-constant CLAIM_STATUS_APPROVED u2)
(define-constant CLAIM_STATUS_REJECTED u3)
(define-constant CLAIM_STATUS_PAID u4)

;; Policy status constants
(define-constant POLICY_STATUS_ACTIVE u1)
(define-constant POLICY_STATUS_EXPIRED u2)
(define-constant POLICY_STATUS_CANCELLED u3)

;; Compensation rates per hour (in micro-STX)
(define-constant BASE_COMPENSATION_RATE u100000) ;; 0.1 STX per hour
(define-constant CRITICAL_MULTIPLIER u300) ;; 3x for critical failures
(define-constant WARNING_MULTIPLIER u200) ;; 2x for warning level failures

;; Minimum downtime for claims (in minutes)
(define-constant MIN_DOWNTIME_THRESHOLD u30)

;; data maps and vars
(define-map insurance-policies
  { policy-id: (string-ascii 64) }
  {
    policyholder: principal,
    equipment-ids: (list 10 (string-ascii 64)),
    coverage-type: (string-ascii 32), ;; "basic", "premium", "enterprise"
    premium-amount: uint,
    coverage-limit: uint, ;; Maximum payout per claim
    deductible: uint,
    effective-date: uint,
    expiry-date: uint,
    status: uint,
    total-claims-paid: uint
  }
)

(define-map downtime-claims
  { claim-id: (string-ascii 64) }
  {
    policy-id: (string-ascii 64),
    equipment-id: (string-ascii 64),
    claimant: principal,
    downtime-start: uint,
    downtime-end: uint,
    downtime-duration: uint, ;; in minutes
    failure-type: (string-ascii 32), ;; "mechanical", "electrical", "software", "scheduled"
    severity-level: uint, ;; 1-5 scale
    production-loss-rate: uint, ;; Units per hour lost
    estimated-loss: uint, ;; Monetary loss estimate
    claimed-amount: uint,
    approved-amount: uint,
    claim-status: uint,
    submitted-at: uint,
    processed-at: (optional uint),
    paid-at: (optional uint),
    evidence-hash: (string-ascii 64)
  }
)

(define-map equipment-coverage
  { policy-id: (string-ascii 64), equipment-id: (string-ascii 64) }
  {
    coverage-start: uint,
    coverage-end: uint,
    hourly-rate: uint,
    max-daily-payout: uint,
    is-active: bool
  }
)

(define-map claim-assessments
  { claim-id: (string-ascii 64) }
  {
    assessor: principal,
    assessment-date: uint,
    downtime-verified: bool,
    severity-confirmed: uint,
    approved-duration: uint,
    rejection-reason: (optional (string-ascii 256)),
    assessment-notes: (string-ascii 512)
  }
)

(define-map premium-payments
  { policy-id: (string-ascii 64), payment-id: uint }
  {
    payment-amount: uint,
    payment-date: uint,
    payment-period-start: uint,
    payment-period-end: uint,
    payment-method: (string-ascii 16)
  }
)

(define-data-var next-claim-id uint u1)
(define-data-var next-policy-id uint u1)
(define-data-var next-payment-id uint u1)
(define-data-var total-reserves uint u0)
(define-data-var total-claims-paid uint u0)

;; private functions
(define-private (calculate-claim-amount 
  (downtime-duration uint)
  (severity-level uint)
  (hourly-rate uint)
  (coverage-limit uint)
)
  (let (
    (base-amount (* (/ downtime-duration u60) hourly-rate)) ;; Convert minutes to hours
    (severity-multiplier (if (<= severity-level u2) u100 (if (<= severity-level u4) WARNING_MULTIPLIER CRITICAL_MULTIPLIER)))
    (calculated-amount (/ (* base-amount severity-multiplier) u100))
  )
    (if (> calculated-amount coverage-limit)
      coverage-limit
      calculated-amount
    )
  )
)

(define-private (is-policy-active (policy-id (string-ascii 64)))
  (let (
    (policy-info (map-get? insurance-policies { policy-id: policy-id }))
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (match policy-info
      policy-data
      (and 
        (is-eq (get status policy-data) POLICY_STATUS_ACTIVE)
        (>= current-time (get effective-date policy-data))
        (<= current-time (get expiry-date policy-data))
      )
      false
    )
  )
)

(define-private (is-equipment-covered (policy-id (string-ascii 64)) (equipment-id (string-ascii 64)))
  (let (
    (coverage-info (map-get? equipment-coverage { policy-id: policy-id, equipment-id: equipment-id }))
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    (match coverage-info
      coverage-data
      (and 
        (get is-active coverage-data)
        (>= current-time (get coverage-start coverage-data))
        (<= current-time (get coverage-end coverage-data))
      )
      false
    )
  )
)

(define-private (validate-claim-data 
  (downtime-start uint)
  (downtime-end uint)
  (severity-level uint)
)
  (and 
    (> downtime-end downtime-start)
    (>= severity-level u1)
    (<= severity-level u5)
    (>= (- downtime-end downtime-start) MIN_DOWNTIME_THRESHOLD)
  )
)

(define-private (generate-claim-id)
  (let (
    (current-id (var-get next-claim-id))
  )
    (var-set next-claim-id (+ current-id u1))
    (concat "CLAIM-" (int-to-ascii current-id))
  )
)

(define-private (generate-policy-id)
  (let (
    (current-id (var-get next-policy-id))
  )
    (var-set next-policy-id (+ current-id u1))
    (concat "POLICY-" (int-to-ascii current-id))
  )
)

;; public functions
(define-public (create-insurance-policy 
  (equipment-ids (list 10 (string-ascii 64)))
  (coverage-type (string-ascii 32))
  (coverage-duration uint) ;; in days
  (coverage-limit uint)
  (deductible uint)
)
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (policy-id (generate-policy-id))
    (expiry-date (+ current-time (* coverage-duration u86400))) ;; Convert days to seconds
    (premium-amount (calculate-premium coverage-type coverage-limit (len equipment-ids)))
  )
    (ok (map-set insurance-policies
      { policy-id: policy-id }
      {
        policyholder: tx-sender,
        equipment-ids: equipment-ids,
        coverage-type: coverage-type,
        premium-amount: premium-amount,
        coverage-limit: coverage-limit,
        deductible: deductible,
        effective-date: current-time,
        expiry-date: expiry-date,
        status: POLICY_STATUS_ACTIVE,
        total-claims-paid: u0
      }
    ))
  )
)

(define-public (add-equipment-coverage 
  (policy-id (string-ascii 64))
  (equipment-id (string-ascii 64))
  (hourly-rate uint)
  (max-daily-payout uint)
)
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (policy-info (unwrap! (map-get? insurance-policies { policy-id: policy-id }) ERR_POLICY_NOT_FOUND))
  )
    (asserts! (is-eq (get policyholder policy-info) tx-sender) ERR_UNAUTHORIZED)
    (asserts! (is-policy-active policy-id) ERR_POLICY_EXPIRED)
    (ok (map-set equipment-coverage
      { policy-id: policy-id, equipment-id: equipment-id }
      {
        coverage-start: current-time,
        coverage-end: (get expiry-date policy-info),
        hourly-rate: hourly-rate,
        max-daily-payout: max-daily-payout,
        is-active: true
      }
    ))
  )
)

(define-public (submit-downtime-claim 
  (policy-id (string-ascii 64))
  (equipment-id (string-ascii 64))
  (downtime-start uint)
  (downtime-end uint)
  (failure-type (string-ascii 32))
  (severity-level uint)
  (production-loss-rate uint)
  (estimated-loss uint)
  (evidence-hash (string-ascii 64))
)
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (claim-id (generate-claim-id))
    (downtime-duration (/ (- downtime-end downtime-start) u60)) ;; Convert to minutes
    (policy-info (unwrap! (map-get? insurance-policies { policy-id: policy-id }) ERR_POLICY_NOT_FOUND))
  )
    (asserts! (is-eq (get policyholder policy-info) tx-sender) ERR_UNAUTHORIZED)
    (asserts! (is-policy-active policy-id) ERR_POLICY_EXPIRED)
    (asserts! (is-equipment-covered policy-id equipment-id) ERR_EQUIPMENT_NOT_COVERED)
    (asserts! (validate-claim-data downtime-start downtime-end severity-level) ERR_INVALID_CLAIM_DATA)
    
    (let (
      (coverage-info (unwrap! (map-get? equipment-coverage { policy-id: policy-id, equipment-id: equipment-id }) ERR_EQUIPMENT_NOT_COVERED))
      (claimed-amount (calculate-claim-amount 
        downtime-duration 
        severity-level 
        (get hourly-rate coverage-info) 
        (get coverage-limit policy-info)
      ))
    )
      (ok (map-set downtime-claims
        { claim-id: claim-id }
        {
          policy-id: policy-id,
          equipment-id: equipment-id,
          claimant: tx-sender,
          downtime-start: downtime-start,
          downtime-end: downtime-end,
          downtime-duration: downtime-duration,
          failure-type: failure-type,
          severity-level: severity-level,
          production-loss-rate: production-loss-rate,
          estimated-loss: estimated-loss,
          claimed-amount: claimed-amount,
          approved-amount: u0,
          claim-status: CLAIM_STATUS_PENDING,
          submitted-at: current-time,
          processed-at: none,
          paid-at: none,
          evidence-hash: evidence-hash
        }
      ))
    )
  )
)

(define-public (assess-claim 
  (claim-id (string-ascii 64))
  (downtime-verified bool)
  (severity-confirmed uint)
  (approved-duration uint)
  (assessment-notes (string-ascii 512))
)
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (claim-info (unwrap! (map-get? downtime-claims { claim-id: claim-id }) ERR_CLAIM_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get claim-status claim-info) CLAIM_STATUS_PENDING) ERR_CLAIM_ALREADY_PROCESSED)
    
    (map-set claim-assessments
      { claim-id: claim-id }
      {
        assessor: tx-sender,
        assessment-date: current-time,
        downtime-verified: downtime-verified,
        severity-confirmed: severity-confirmed,
        approved-duration: approved-duration,
        rejection-reason: none,
        assessment-notes: assessment-notes
      }
    )
    
    (if downtime-verified
      (begin
        (try! (approve-claim claim-id severity-confirmed approved-duration))
        (ok true)
      )
      (begin
        (try! (reject-claim claim-id "Downtime not verified"))
        (ok false)
      )
    )
  )
)

(define-public (approve-claim 
  (claim-id (string-ascii 64))
  (final-severity uint)
  (approved-duration uint)
)
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (claim-info (unwrap! (map-get? downtime-claims { claim-id: claim-id }) ERR_CLAIM_NOT_FOUND))
    (policy-info (unwrap! (map-get? insurance-policies { policy-id: (get policy-id claim-info) }) ERR_POLICY_NOT_FOUND))
    (coverage-info (unwrap! (map-get? equipment-coverage { policy-id: (get policy-id claim-info), equipment-id: (get equipment-id claim-info) }) ERR_EQUIPMENT_NOT_COVERED))
  )
    (let (
      (approved-amount (calculate-claim-amount 
        approved-duration 
        final-severity 
        (get hourly-rate coverage-info) 
        (get coverage-limit policy-info)
      ))
      (final-amount (if (> approved-amount (get deductible policy-info))
        (- approved-amount (get deductible policy-info))
        u0
      ))
    )
      (map-set downtime-claims
        { claim-id: claim-id }
        (merge claim-info {
          approved-amount: final-amount,
          claim-status: CLAIM_STATUS_APPROVED,
          processed-at: (some current-time)
        })
      )
      (ok final-amount)
    )
  )
)

(define-public (reject-claim 
  (claim-id (string-ascii 64))
  (rejection-reason (string-ascii 256))
)
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (claim-info (unwrap! (map-get? downtime-claims { claim-id: claim-id }) ERR_CLAIM_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-set downtime-claims
      { claim-id: claim-id }
      (merge claim-info {
        claim-status: CLAIM_STATUS_REJECTED,
        processed-at: (some current-time)
      })
    )
    (ok true)
  )
)

(define-public (process-payout (claim-id (string-ascii 64)))
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (claim-info (unwrap! (map-get? downtime-claims { claim-id: claim-id }) ERR_CLAIM_NOT_FOUND))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get claim-status claim-info) CLAIM_STATUS_APPROVED) ERR_CLAIM_UNDER_REVIEW)
    (asserts! (> (get approved-amount claim-info) u0) ERR_INVALID_CLAIM_DATA)
    
    ;; In a real implementation, this would transfer funds
    ;; For now, we just mark as paid
    (map-set downtime-claims
      { claim-id: claim-id }
      (merge claim-info {
        claim-status: CLAIM_STATUS_PAID,
        paid-at: (some current-time)
      })
    )
    
    ;; Update total claims paid
    (var-set total-claims-paid (+ (var-get total-claims-paid) (get approved-amount claim-info)))
    
    (ok (get approved-amount claim-info))
  )
)

(define-private (calculate-premium 
  (coverage-type (string-ascii 32))
  (coverage-limit uint)
  (equipment-count uint)
)
  ;; Simplified premium calculation
  (let (
    (base-rate (if (is-eq coverage-type "basic") u1000 (if (is-eq coverage-type "premium") u2000 u3000)))
    (coverage-factor (/ coverage-limit u100000)) ;; Scale by coverage limit
    (equipment-factor (* equipment-count u500))
  )
    (+ base-rate coverage-factor equipment-factor)
  )
)

;; read-only functions
(define-read-only (get-policy-info (policy-id (string-ascii 64)))
  (map-get? insurance-policies { policy-id: policy-id })
)

(define-read-only (get-claim-info (claim-id (string-ascii 64)))
  (map-get? downtime-claims { claim-id: claim-id })
)

(define-read-only (get-equipment-coverage-info (policy-id (string-ascii 64)) (equipment-id (string-ascii 64)))
  (map-get? equipment-coverage { policy-id: policy-id, equipment-id: equipment-id })
)

(define-read-only (get-claim-assessment (claim-id (string-ascii 64)))
  (map-get? claim-assessments { claim-id: claim-id })
)

(define-read-only (get-total-claims-paid)
  (var-get total-claims-paid)
)

(define-read-only (get-contract-reserves)
  (var-get total-reserves)
)
