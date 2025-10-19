;; Machinery Health Oracle
;; Industrial IoT sensor data integration for equipment health monitoring and failure prediction

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u401))
(define-constant ERR_EQUIPMENT_NOT_FOUND (err u404))
(define-constant ERR_INVALID_SENSOR_DATA (err u400))
(define-constant ERR_SENSOR_ALREADY_REGISTERED (err u409))
(define-constant ERR_EQUIPMENT_ALREADY_REGISTERED (err u410))
(define-constant ERR_INSUFFICIENT_READINGS (err u412))
(define-constant ERR_INVALID_THRESHOLD (err u413))

;; Health score thresholds
(define-constant CRITICAL_THRESHOLD u20)
(define-constant WARNING_THRESHOLD u50)
(define-constant OPTIMAL_THRESHOLD u80)

;; Sensor reading limits
(define-constant MAX_TEMPERATURE u150) ;; Celsius
(define-constant MAX_VIBRATION u100) ;; mm/s RMS
(define-constant MAX_PRESSURE u1000) ;; PSI

;; data maps and vars
(define-map equipment-registry
  { equipment-id: (string-ascii 64) }
  {
    owner: principal,
    equipment-type: (string-ascii 32),
    manufacturer: (string-ascii 32),
    model: (string-ascii 32),
    installation-date: uint,
    is-active: bool,
    last-maintenance: uint,
    health-score: uint
  }
)

(define-map sensor-registry
  { sensor-id: (string-ascii 64) }
  {
    equipment-id: (string-ascii 64),
    sensor-type: (string-ascii 16), ;; "temperature", "vibration", "pressure", "performance"
    installation-date: uint,
    is-active: bool,
    calibration-date: uint
  }
)

(define-map sensor-readings
  { sensor-id: (string-ascii 64), timestamp: uint }
  {
    value: uint,
    unit: (string-ascii 8),
    quality-score: uint, ;; 0-100, data quality indicator
    operator: principal
  }
)

(define-map equipment-health-history
  { equipment-id: (string-ascii 64), timestamp: uint }
  {
    health-score: uint,
    temperature-avg: uint,
    vibration-avg: uint,
    pressure-avg: uint,
    maintenance-due: bool,
    failure-risk: uint ;; 0-100 percentage
  }
)

(define-map maintenance-alerts
  { alert-id: (string-ascii 64) }
  {
    equipment-id: (string-ascii 64),
    alert-type: (string-ascii 16), ;; "scheduled", "predictive", "emergency"
    severity: uint, ;; 1-5 scale
    created-at: uint,
    resolved-at: (optional uint),
    description: (string-ascii 256)
  }
)

(define-data-var next-alert-id uint u1)
(define-data-var total-equipment uint u0)
(define-data-var total-sensors uint u0)

;; private functions
(define-private (calculate-health-score (equipment-id (string-ascii 64)))
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (temp-reading (get-latest-sensor-reading equipment-id "temperature"))
    (vibration-reading (get-latest-sensor-reading equipment-id "vibration"))
    (pressure-reading (get-latest-sensor-reading equipment-id "pressure"))
  )
    (let (
      (temp-score (calculate-sensor-health-contribution temp-reading MAX_TEMPERATURE))
      (vibration-score (calculate-sensor-health-contribution vibration-reading MAX_VIBRATION))
      (pressure-score (calculate-sensor-health-contribution pressure-reading MAX_PRESSURE))
      (avg-score (/ (+ temp-score vibration-score pressure-score) u3))
    )
      avg-score
    )
  )
)

(define-private (calculate-sensor-health-contribution (reading uint) (max-value uint))
  (if (> reading max-value)
    u0
    (- u100 (/ (* reading u100) max-value))
  )
)

(define-private (get-latest-sensor-reading (equipment-id (string-ascii 64)) (sensor-type (string-ascii 16)))
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
  )
    ;; Simplified - would normally query most recent reading
    u50 ;; Default value for demo
  )
)

(define-private (should-trigger-alert (equipment-id (string-ascii 64)) (health-score uint))
  (or 
    (<= health-score CRITICAL_THRESHOLD)
    (and (<= health-score WARNING_THRESHOLD) (> health-score CRITICAL_THRESHOLD))
  )
)

(define-private (generate-alert-id)
  (let (
    (current-id (var-get next-alert-id))
  )
    (var-set next-alert-id (+ current-id u1))
    (int-to-ascii current-id)
  )
)

;; public functions
(define-public (register-equipment 
  (equipment-id (string-ascii 64))
  (equipment-type (string-ascii 32))
  (manufacturer (string-ascii 32))
  (model (string-ascii 32))
)
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (existing-equipment (map-get? equipment-registry { equipment-id: equipment-id }))
  )
    (asserts! (is-none existing-equipment) ERR_EQUIPMENT_ALREADY_REGISTERED)
    (ok (map-set equipment-registry
      { equipment-id: equipment-id }
      {
        owner: tx-sender,
        equipment-type: equipment-type,
        manufacturer: manufacturer,
        model: model,
        installation-date: current-time,
        is-active: true,
        last-maintenance: current-time,
        health-score: u100
      }
    ))
  )
)

(define-public (register-sensor 
  (sensor-id (string-ascii 64))
  (equipment-id (string-ascii 64))
  (sensor-type (string-ascii 16))
)
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (existing-sensor (map-get? sensor-registry { sensor-id: sensor-id }))
    (equipment-exists (map-get? equipment-registry { equipment-id: equipment-id }))
  )
    (asserts! (is-some equipment-exists) ERR_EQUIPMENT_NOT_FOUND)
    (asserts! (is-none existing-sensor) ERR_SENSOR_ALREADY_REGISTERED)
    (ok (map-set sensor-registry
      { sensor-id: sensor-id }
      {
        equipment-id: equipment-id,
        sensor-type: sensor-type,
        installation-date: current-time,
        is-active: true,
        calibration-date: current-time
      }
    ))
  )
)

(define-public (record-sensor-reading 
  (sensor-id (string-ascii 64))
  (value uint)
  (unit (string-ascii 8))
  (quality-score uint)
)
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (sensor-info (map-get? sensor-registry { sensor-id: sensor-id }))
  )
    (asserts! (is-some sensor-info) ERR_EQUIPMENT_NOT_FOUND)
    (asserts! (<= quality-score u100) ERR_INVALID_SENSOR_DATA)
    (ok (map-set sensor-readings
      { sensor-id: sensor-id, timestamp: current-time }
      {
        value: value,
        unit: unit,
        quality-score: quality-score,
        operator: tx-sender
      }
    ))
  )
)

(define-public (update-equipment-health (equipment-id (string-ascii 64)))
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (equipment-info (unwrap! (map-get? equipment-registry { equipment-id: equipment-id }) ERR_EQUIPMENT_NOT_FOUND))
    (new-health-score (calculate-health-score equipment-id))
  )
    ;; Update equipment health score
    (map-set equipment-registry
      { equipment-id: equipment-id }
      (merge equipment-info { health-score: new-health-score })
    )
    
    ;; Store health history
    (map-set equipment-health-history
      { equipment-id: equipment-id, timestamp: current-time }
      {
        health-score: new-health-score,
        temperature-avg: (get-latest-sensor-reading equipment-id "temperature"),
        vibration-avg: (get-latest-sensor-reading equipment-id "vibration"),
        pressure-avg: (get-latest-sensor-reading equipment-id "pressure"),
        maintenance-due: (<= new-health-score WARNING_THRESHOLD),
        failure-risk: (if (<= new-health-score CRITICAL_THRESHOLD) u90 (if (<= new-health-score WARNING_THRESHOLD) u50 u10))
      }
    )
    
    ;; Trigger alert if necessary
    (if (should-trigger-alert equipment-id new-health-score)
      (begin
        (unwrap-panic (trigger-maintenance-alert equipment-id new-health-score))
        (ok new-health-score)
      )
      (ok new-health-score)
    )
  )
)

(define-public (trigger-maintenance-alert 
  (equipment-id (string-ascii 64))
  (health-score uint)
)
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (alert-id (generate-alert-id))
    (severity (if (<= health-score CRITICAL_THRESHOLD) u5 u3))
    (alert-type (if (<= health-score CRITICAL_THRESHOLD) "emergency" "predictive"))
  )
    (map-set maintenance-alerts
      { alert-id: alert-id }
      {
        equipment-id: equipment-id,
        alert-type: alert-type,
        severity: severity,
        created-at: current-time,
        resolved-at: none,
        description: "Equipment health score below threshold - maintenance required"
      }
    )
    (ok true)
  )
)

(define-public (resolve-maintenance-alert (alert-id (string-ascii 64)))
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (alert-info (unwrap! (map-get? maintenance-alerts { alert-id: alert-id }) ERR_EQUIPMENT_NOT_FOUND))
  )
    (asserts! (is-none (get resolved-at alert-info)) ERR_INVALID_SENSOR_DATA)
    (ok (map-set maintenance-alerts
      { alert-id: alert-id }
      (merge alert-info { resolved-at: (some current-time) })
    ))
  )
)

(define-public (update-maintenance-record 
  (equipment-id (string-ascii 64))
  (maintenance-type (string-ascii 32))
)
  (let (
    (current-time (unwrap-panic (get-stacks-block-info? time (- stacks-block-height u1))))
    (equipment-info (unwrap! (map-get? equipment-registry { equipment-id: equipment-id }) ERR_EQUIPMENT_NOT_FOUND))
  )
    (asserts! (is-eq (get owner equipment-info) tx-sender) ERR_UNAUTHORIZED)
    (ok (map-set equipment-registry
      { equipment-id: equipment-id }
      (merge equipment-info { last-maintenance: current-time, health-score: u100 })
    ))
  )
)

;; read-only functions
(define-read-only (get-equipment-info (equipment-id (string-ascii 64)))
  (map-get? equipment-registry { equipment-id: equipment-id })
)

(define-read-only (get-sensor-info (sensor-id (string-ascii 64)))
  (map-get? sensor-registry { sensor-id: sensor-id })
)

(define-read-only (get-equipment-health (equipment-id (string-ascii 64)) (timestamp uint))
  (map-get? equipment-health-history { equipment-id: equipment-id, timestamp: timestamp })
)

(define-read-only (get-maintenance-alert (alert-id (string-ascii 64)))
  (map-get? maintenance-alerts { alert-id: alert-id })
)

(define-read-only (get-sensor-reading (sensor-id (string-ascii 64)) (timestamp uint))
  (map-get? sensor-readings { sensor-id: sensor-id, timestamp: timestamp })
)
