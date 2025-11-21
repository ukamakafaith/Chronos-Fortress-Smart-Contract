;; Chronos Fortress Smart Contract
;; A temporal security fortress with time-barriers, extraction limits, and sentinel authorization

;; Constants
(define-constant fortress-architect tx-sender)
(define-constant err-architect-only (err u100))
(define-constant err-access-denied (err u101))
(define-constant err-fortress-sealed (err u102))
(define-constant err-insufficient-reserves (err u103))
(define-constant err-invalid-quantity (err u104))
(define-constant err-fortress-exists (err u105))
(define-constant err-fortress-not-found (err u106))
(define-constant err-extraction-limit (err u107))
(define-constant err-cooldown-active (err u108))
(define-constant err-invalid-temporal-lock (err u109))
(define-constant err-sentinel-exists (err u110))
(define-constant err-not-sentinel (err u111))
(define-constant err-invalid-input (err u112))

;; Data Variables
(define-data-var fortress-registry uint u0)
(define-data-var lockdown-protocol bool false)
(define-data-var global-levy-percentage uint u100) ;; 1% levy (in basis points)

;; Data Maps
(define-map fortresses
  uint
  {
    architect: principal,
    reserves: uint,
    temporal-barrier: uint,
    cycle-threshold: uint,
    extracted-this-cycle: uint,
    last-extraction: uint,
    operational: bool,
    sentinel-consensus: uint
  }
)

(define-map fortress-sentinels
  {fortress-id: uint, sentinel: principal}
  {authorized: bool, commissioned-at: uint}
)

(define-map extraction-mandates
  {fortress-id: uint, mandate-id: uint}
  {quantity: uint, beneficiary: principal, endorsements: uint, executed: bool, initiated-at: uint}
)

(define-map architect-fortress-registry principal (list 50 uint))

;; Private Functions
(define-private (is-fortress-architect (fortress-id uint) (invoker principal))
  (match (map-get? fortresses fortress-id)
    fortress-data (is-eq (get architect fortress-data) invoker)
    false
  )
)

(define-private (is-sentinel (fortress-id uint) (invoker principal))
  (default-to false 
    (get authorized (map-get? fortress-sentinels {fortress-id: fortress-id, sentinel: invoker}))
  )
)

(define-private (get-current-cycle)
  (/ block-height u144) ;; Approx blocks per cycle
)

(define-private (reset-cycle-threshold (fortress-id uint) (fortress-data (tuple (architect principal) (reserves uint) (temporal-barrier uint) (cycle-threshold uint) (extracted-this-cycle uint) (last-extraction uint) (operational bool) (sentinel-consensus uint))))
  (let ((current-cycle (get-current-cycle)))
    (if (> current-cycle (get last-extraction fortress-data))
      (map-set fortresses fortress-id (merge fortress-data {extracted-this-cycle: u0, last-extraction: current-cycle}))
      true
    )
  )
)

(define-private (validate-principal (subject principal))
  (not (is-eq subject fortress-architect))
)

;; Public Functions - Fortress Management
(define-public (construct-fortress (temporal-lock-blocks uint) (cycle-threshold uint) (sentinel-consensus uint))
  (let (
    (fortress-id (+ (var-get fortress-registry) u1))
    (current-height block-height)
  )
    (asserts! (> temporal-lock-blocks u0) err-invalid-temporal-lock)
    (asserts! (> cycle-threshold u0) err-invalid-quantity)
    (asserts! (> sentinel-consensus u0) err-invalid-quantity)
    
    (map-set fortresses fortress-id {
      architect: tx-sender,
      reserves: u0,
      temporal-barrier: (+ current-height temporal-lock-blocks),
      cycle-threshold: cycle-threshold,
      extracted-this-cycle: u0,
      last-extraction: (get-current-cycle),
      operational: true,
      sentinel-consensus: sentinel-consensus
    })
    
    (match (map-get? architect-fortress-registry tx-sender)
      existing-fortresses (map-set architect-fortress-registry tx-sender (unwrap! (as-max-len? (append existing-fortresses fortress-id) u50) err-fortress-exists))
      (map-set architect-fortress-registry tx-sender (list fortress-id))
    )
    
    (var-set fortress-registry fortress-id)
    (ok fortress-id)
  )
)

(define-public (provision (fortress-id uint) (quantity uint))
  (let ((fortress-data (unwrap! (map-get? fortresses fortress-id) err-fortress-not-found)))
    (asserts! (> fortress-id u0) err-invalid-input)
    (asserts! (<= fortress-id (var-get fortress-registry)) err-fortress-not-found)
    (asserts! (get operational fortress-data) err-fortress-sealed)
    (asserts! (> quantity u0) err-invalid-quantity)
    (asserts! (not (var-get lockdown-protocol)) err-fortress-sealed)
    
    (try! (stx-transfer? quantity tx-sender (as-contract tx-sender)))
    
    (map-set fortresses fortress-id (merge fortress-data {reserves: (+ (get reserves fortress-data) quantity)}))
    (ok true)
  )
)

(define-public (extract (fortress-id uint) (quantity uint))
  (let (
    (fortress-data (unwrap! (map-get? fortresses fortress-id) err-fortress-not-found))
    (current-height block-height)
  )
    (asserts! (> fortress-id u0) err-invalid-input)
    (asserts! (<= fortress-id (var-get fortress-registry)) err-fortress-not-found)
    (asserts! (> quantity u0) err-invalid-quantity)
    (asserts! (is-fortress-architect fortress-id tx-sender) err-access-denied)
    (asserts! (get operational fortress-data) err-fortress-sealed)
    (asserts! (>= current-height (get temporal-barrier fortress-data)) err-fortress-sealed)
    (asserts! (<= quantity (get reserves fortress-data)) err-insufficient-reserves)
    (asserts! (not (var-get lockdown-protocol)) err-fortress-sealed)
    
    (reset-cycle-threshold fortress-id fortress-data)
    
    (let ((updated-fortress (unwrap! (map-get? fortresses fortress-id) err-fortress-not-found)))
      (asserts! (<= (+ (get extracted-this-cycle updated-fortress) quantity) (get cycle-threshold updated-fortress)) err-extraction-limit)
      
      (try! (as-contract (stx-transfer? quantity tx-sender (get architect updated-fortress))))
      
      (map-set fortresses fortress-id (merge updated-fortress {
        reserves: (- (get reserves updated-fortress) quantity),
        extracted-this-cycle: (+ (get extracted-this-cycle updated-fortress) quantity)
      }))
      (ok true)
    )
  )
)

;; Sentinel Management
(define-public (commission-sentinel (fortress-id uint) (sentinel principal))
  (let ((fortress-data (unwrap! (map-get? fortresses fortress-id) err-fortress-not-found)))
    (asserts! (> fortress-id u0) err-invalid-input)
    (asserts! (<= fortress-id (var-get fortress-registry)) err-fortress-not-found)
    (asserts! (validate-principal sentinel) err-invalid-input)
    (asserts! (is-fortress-architect fortress-id tx-sender) err-access-denied)
    (asserts! (is-none (map-get? fortress-sentinels {fortress-id: fortress-id, sentinel: sentinel})) err-sentinel-exists)
    
    (map-set fortress-sentinels {fortress-id: fortress-id, sentinel: sentinel} 
      {authorized: true, commissioned-at: block-height})
    (ok true)
  )
)

(define-public (decommission-sentinel (fortress-id uint) (sentinel principal))
  (let ((fortress-data (unwrap! (map-get? fortresses fortress-id) err-fortress-not-found)))
    (asserts! (> fortress-id u0) err-invalid-input)
    (asserts! (<= fortress-id (var-get fortress-registry)) err-fortress-not-found)
    (asserts! (validate-principal sentinel) err-invalid-input)
    (asserts! (is-fortress-architect fortress-id tx-sender) err-access-denied)
    
    (map-delete fortress-sentinels {fortress-id: fortress-id, sentinel: sentinel})
    (ok true)
  )
)

;; Multi-Signature Extraction
(define-public (initiate-extraction-mandate (fortress-id uint) (mandate-id uint) (quantity uint) (beneficiary principal))
  (let ((fortress-data (unwrap! (map-get? fortresses fortress-id) err-fortress-not-found)))
    (asserts! (> fortress-id u0) err-invalid-input)
    (asserts! (<= fortress-id (var-get fortress-registry)) err-fortress-not-found)
    (asserts! (> mandate-id u0) err-invalid-input)
    (asserts! (validate-principal beneficiary) err-invalid-input)
    (asserts! (or (is-fortress-architect fortress-id tx-sender) (is-sentinel fortress-id tx-sender)) err-access-denied)
    (asserts! (> quantity u0) err-invalid-quantity)
    (asserts! (<= quantity (get reserves fortress-data)) err-insufficient-reserves)
    
    (map-set extraction-mandates {fortress-id: fortress-id, mandate-id: mandate-id}
      {quantity: quantity, beneficiary: beneficiary, endorsements: u1, executed: false, initiated-at: block-height})
    (ok true)
  )
)

(define-public (endorse-extraction-mandate (fortress-id uint) (mandate-id uint))
  (let (
    (fortress-data (unwrap! (map-get? fortresses fortress-id) err-fortress-not-found))
    (mandate-data (unwrap! (map-get? extraction-mandates {fortress-id: fortress-id, mandate-id: mandate-id}) err-fortress-not-found))
  )
    (asserts! (> fortress-id u0) err-invalid-input)
    (asserts! (<= fortress-id (var-get fortress-registry)) err-fortress-not-found)
    (asserts! (> mandate-id u0) err-invalid-input)
    (asserts! (is-sentinel fortress-id tx-sender) err-not-sentinel)
    (asserts! (not (get executed mandate-data)) err-fortress-sealed)
    
    (map-set extraction-mandates {fortress-id: fortress-id, mandate-id: mandate-id}
      (merge mandate-data {endorsements: (+ (get endorsements mandate-data) u1)}))
    (ok true)
  )
)

(define-public (execute-extraction-mandate (fortress-id uint) (mandate-id uint))
  (let (
    (fortress-data (unwrap! (map-get? fortresses fortress-id) err-fortress-not-found))
    (mandate-data (unwrap! (map-get? extraction-mandates {fortress-id: fortress-id, mandate-id: mandate-id}) err-fortress-not-found))
  )
    (asserts! (> fortress-id u0) err-invalid-input)
    (asserts! (<= fortress-id (var-get fortress-registry)) err-fortress-not-found)
    (asserts! (> mandate-id u0) err-invalid-input)
    (asserts! (>= (get endorsements mandate-data) (get sentinel-consensus fortress-data)) err-access-denied)
    (asserts! (not (get executed mandate-data)) err-fortress-sealed)
    (asserts! (<= (get quantity mandate-data) (get reserves fortress-data)) err-insufficient-reserves)
    
    (try! (as-contract (stx-transfer? (get quantity mandate-data) tx-sender (get beneficiary mandate-data))))
    
    (map-set fortresses fortress-id (merge fortress-data {reserves: (- (get reserves fortress-data) (get quantity mandate-data))}))
    (map-set extraction-mandates {fortress-id: fortress-id, mandate-id: mandate-id}
      (merge mandate-data {executed: true}))
    (ok true)
  )
)

;; Fortress Configuration
(define-public (adjust-temporal-barrier (fortress-id uint) (new-temporal-lock uint))
  (let ((fortress-data (unwrap! (map-get? fortresses fortress-id) err-fortress-not-found)))
    (asserts! (> fortress-id u0) err-invalid-input)
    (asserts! (<= fortress-id (var-get fortress-registry)) err-fortress-not-found)
    (asserts! (is-fortress-architect fortress-id tx-sender) err-access-denied)
    (asserts! (> new-temporal-lock block-height) err-invalid-temporal-lock)
    
    (map-set fortresses fortress-id (merge fortress-data {temporal-barrier: new-temporal-lock}))
    (ok true)
  )
)

(define-public (adjust-cycle-threshold (fortress-id uint) (new-threshold uint))
  (let ((fortress-data (unwrap! (map-get? fortresses fortress-id) err-fortress-not-found)))
    (asserts! (> fortress-id u0) err-invalid-input)
    (asserts! (<= fortress-id (var-get fortress-registry)) err-fortress-not-found)
    (asserts! (is-fortress-architect fortress-id tx-sender) err-access-denied)
    (asserts! (> new-threshold u0) err-invalid-quantity)
    
    (map-set fortresses fortress-id (merge fortress-data {cycle-threshold: new-threshold}))
    (ok true)
  )
)

(define-public (toggle-fortress-operational-status (fortress-id uint))
  (let ((fortress-data (unwrap! (map-get? fortresses fortress-id) err-fortress-not-found)))
    (asserts! (> fortress-id u0) err-invalid-input)
    (asserts! (<= fortress-id (var-get fortress-registry)) err-fortress-not-found)
    (asserts! (is-fortress-architect fortress-id tx-sender) err-access-denied)
    
    (map-set fortresses fortress-id (merge fortress-data {operational: (not (get operational fortress-data))}))
    (ok true)
  )
)

;; Emergency Functions
(define-public (toggle-lockdown-protocol)
  (begin
    (asserts! (is-eq tx-sender fortress-architect) err-architect-only)
    (var-set lockdown-protocol (not (var-get lockdown-protocol)))
    (ok true)
  )
)

;; Read-Only Functions
(define-read-only (get-fortress-details (fortress-id uint))
  (map-get? fortresses fortress-id)
)

(define-read-only (get-fortress-reserves (fortress-id uint))
  (match (map-get? fortresses fortress-id)
    fortress-data (ok (get reserves fortress-data))
    err-fortress-not-found
  )
)

(define-read-only (get-architect-fortresses (architect principal))
  (default-to (list) (map-get? architect-fortress-registry architect))
)

(define-read-only (is-fortress-accessible (fortress-id uint))
  (match (map-get? fortresses fortress-id)
    fortress-data (ok (>= block-height (get temporal-barrier fortress-data)))
    err-fortress-not-found
  )
)

(define-read-only (get-mandate-details (fortress-id uint) (mandate-id uint))
  (map-get? extraction-mandates {fortress-id: fortress-id, mandate-id: mandate-id})
)

(define-read-only (get-remaining-cycle-threshold (fortress-id uint))
  (match (map-get? fortresses fortress-id)
    fortress-data 
      (if (> (get-current-cycle) (get last-extraction fortress-data))
        (ok (get cycle-threshold fortress-data))
        (ok (- (get cycle-threshold fortress-data) (get extracted-this-cycle fortress-data)))
      )
    err-fortress-not-found
  )
)

(define-read-only (get-lockdown-status)
  (ok (var-get lockdown-protocol))
)

(define-read-only (get-total-fortresses)
  (ok (var-get fortress-registry))
)