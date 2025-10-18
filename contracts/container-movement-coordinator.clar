;; title: container-movement-coordinator
;; Smart contract for coordinating container movements within port operations
;; Manages container registration, tracking, berth allocation, and gate operations

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_CONTAINER_NOT_FOUND (err u101))
(define-constant ERR_CONTAINER_EXISTS (err u102))
(define-constant ERR_INVALID_STATUS (err u103))
(define-constant ERR_BERTH_OCCUPIED (err u104))
(define-constant ERR_BERTH_NOT_FOUND (err u105))
(define-constant ERR_GATE_CLOSED (err u106))
(define-constant ERR_INVALID_MOVEMENT (err u107))
(define-constant ERR_INSUFFICIENT_CAPACITY (err u108))

;; Container status constants
(define-constant STATUS_ARRIVED u1)
(define-constant STATUS_IN_YARD u2)
(define-constant STATUS_AT_BERTH u3)
(define-constant STATUS_LOADING u4)
(define-constant STATUS_UNLOADING u5)
(define-constant STATUS_DEPARTED u6)
(define-constant STATUS_PENDING u7)

;; data maps
(define-map containers
  { container-id: (string-ascii 20) }
  {
    owner: principal,
    shipping-line: (string-ascii 50),
    size: (string-ascii 10),
    weight: uint,
    cargo-type: (string-ascii 30),
    status: uint,
    current-location: (string-ascii 50),
    berth-assignment: (optional (string-ascii 20)),
    arrival-time: uint,
    departure-time: (optional uint),
    handling-priority: uint,
    gate-pass: bool,
    customs-cleared: bool,
    damage-report: (optional (string-ascii 200))
  }
)

(define-map berths
  { berth-id: (string-ascii 20) }
  {
    capacity: uint,
    occupied-slots: uint,
    vessel-assigned: (optional (string-ascii 50)),
    operator: principal,
    status: (string-ascii 20),
    depth: uint,
    equipment-available: bool
  }
)

(define-map movements
  { movement-id: uint }
  {
    container-id: (string-ascii 20),
    from-location: (string-ascii 50),
    to-location: (string-ascii 50),
    timestamp: uint,
    operator: principal,
    equipment-used: (string-ascii 30),
    cost: uint,
    completion-status: bool
  }
)

(define-map gate-operations
  { gate-id: (string-ascii 10) }
  {
    status: (string-ascii 20),
    operator: principal,
    throughput-capacity: uint,
    current-queue: uint,
    processing-time: uint,
    last-maintenance: uint
  }
)

(define-map authorized-operators
  { operator: principal }
  { role: (string-ascii 30), permissions: uint, active: bool }
)

;; data vars
(define-data-var next-movement-id uint u1)
(define-data-var total-containers uint u0)
(define-data-var port-capacity uint u10000)
(define-data-var emergency-status bool false)

;; private functions
(define-private (is-authorized (operator principal) (required-permission uint))
  (match (map-get? authorized-operators { operator: operator })
    auth-data (and (get active auth-data) (>= (get permissions auth-data) required-permission))
    false
  )
)

(define-private (is-valid-status (status uint))
  (and (>= status u1) (<= status u7))
)

(define-private (calculate-handling-priority (cargo-type (string-ascii 30)) (weight uint))
  (if (is-eq cargo-type "hazardous")
    u10
    (if (> weight u30000)
      u8
      u5
    )
  )
)

(define-private (update-berth-occupancy (berth-id (string-ascii 20)) (change int))
  (match (map-get? berths { berth-id: berth-id })
    berth-data
    (let (
      (new-occupied (+ (get occupied-slots berth-data) (if (> change 0) (to-uint change) (- (get occupied-slots berth-data) (to-uint (* change -1))))))
    )
      (if (<= new-occupied (get capacity berth-data))
        (map-set berths { berth-id: berth-id }
          (merge berth-data { occupied-slots: new-occupied })
        )
        false
      )
    )
    false
  )
)

;; public functions

;; Administrative functions
(define-public (add-authorized-operator (operator principal) (role (string-ascii 30)) (permissions uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (ok (map-set authorized-operators
      { operator: operator }
      { role: role, permissions: permissions, active: true }
    ))
  )
)

(define-public (setup-berth (berth-id (string-ascii 20)) (capacity uint) (operator principal) (depth uint))
  (begin
    (asserts! (is-authorized tx-sender u5) ERR_UNAUTHORIZED)
    (ok (map-set berths
      { berth-id: berth-id }
      {
        capacity: capacity,
        occupied-slots: u0,
        vessel-assigned: none,
        operator: operator,
        status: "available",
        depth: depth,
        equipment-available: true
      }
    ))
  )
)

(define-public (setup-gate (gate-id (string-ascii 10)) (capacity uint) (operator principal))
  (begin
    (asserts! (is-authorized tx-sender u5) ERR_UNAUTHORIZED)
    (ok (map-set gate-operations
      { gate-id: gate-id }
      {
        status: "open",
        operator: operator,
        throughput-capacity: capacity,
        current-queue: u0,
        processing-time: u300,
        last-maintenance: block-height
      }
    ))
  )
)

;; Container management functions
(define-public (register-container
  (container-id (string-ascii 20))
  (owner principal)
  (shipping-line (string-ascii 50))
  (size (string-ascii 10))
  (weight uint)
  (cargo-type (string-ascii 30))
)
  (let (
    (priority (calculate-handling-priority cargo-type weight))
  )
    (asserts! (is-authorized tx-sender u3) ERR_UNAUTHORIZED)
    (asserts! (is-none (map-get? containers { container-id: container-id })) ERR_CONTAINER_EXISTS)
    (map-set containers
      { container-id: container-id }
      {
        owner: owner,
        shipping-line: shipping-line,
        size: size,
        weight: weight,
        cargo-type: cargo-type,
        status: STATUS_ARRIVED,
        current-location: "arrival-gate",
        berth-assignment: none,
        arrival-time: block-height,
        departure-time: none,
        handling-priority: priority,
        gate-pass: false,
        customs-cleared: false,
        damage-report: none
      }
    )
    (var-set total-containers (+ (var-get total-containers) u1))
    (ok container-id)
  )
)

(define-public (update-container-status (container-id (string-ascii 20)) (new-status uint))
  (begin
    (asserts! (is-authorized tx-sender u3) ERR_UNAUTHORIZED)
    (asserts! (is-valid-status new-status) ERR_INVALID_STATUS)
    (match (map-get? containers { container-id: container-id })
      container-data
      (begin
        (map-set containers { container-id: container-id }
          (merge container-data { status: new-status })
        )
        (ok true)
      )
      ERR_CONTAINER_NOT_FOUND
    )
  )
)

(define-public (assign-berth (container-id (string-ascii 20)) (berth-id (string-ascii 20)))
  (begin
    (asserts! (is-authorized tx-sender u4) ERR_UNAUTHORIZED)
    (match (map-get? containers { container-id: container-id })
      container-data
      (match (map-get? berths { berth-id: berth-id })
        berth-data
        (if (< (get occupied-slots berth-data) (get capacity berth-data))
          (begin
            (map-set containers { container-id: container-id }
              (merge container-data {
                berth-assignment: (some berth-id),
                current-location: berth-id,
                status: STATUS_AT_BERTH
              })
            )
            (update-berth-occupancy berth-id 1)
            (ok true)
          )
          ERR_BERTH_OCCUPIED
        )
        ERR_BERTH_NOT_FOUND
      )
      ERR_CONTAINER_NOT_FOUND
    )
  )
)

(define-public (record-movement
  (container-id (string-ascii 20))
  (from-location (string-ascii 50))
  (to-location (string-ascii 50))
  (equipment-used (string-ascii 30))
  (cost uint)
)
  (let (
    (movement-id (var-get next-movement-id))
  )
    (asserts! (is-authorized tx-sender u3) ERR_UNAUTHORIZED)
    (asserts! (is-some (map-get? containers { container-id: container-id })) ERR_CONTAINER_NOT_FOUND)
    (map-set movements
      { movement-id: movement-id }
      {
        container-id: container-id,
        from-location: from-location,
        to-location: to-location,
        timestamp: block-height,
        operator: tx-sender,
        equipment-used: equipment-used,
        cost: cost,
        completion-status: true
      }
    )
    (match (map-get? containers { container-id: container-id })
      container-data
      (map-set containers { container-id: container-id }
        (merge container-data { current-location: to-location })
      )
      true
    )
    (var-set next-movement-id (+ movement-id u1))
    (ok movement-id)
  )
)

(define-public (process-gate-entry (container-id (string-ascii 20)) (gate-id (string-ascii 10)))
  (begin
    (asserts! (is-authorized tx-sender u2) ERR_UNAUTHORIZED)
    (match (map-get? gate-operations { gate-id: gate-id })
      gate-data
      (if (is-eq (get status gate-data) "open")
        (match (map-get? containers { container-id: container-id })
          container-data
          (begin
            (map-set containers { container-id: container-id }
              (merge container-data {
                gate-pass: true,
                status: STATUS_IN_YARD,
                current-location: "container-yard"
              })
            )
            (ok true)
          )
          ERR_CONTAINER_NOT_FOUND
        )
        ERR_GATE_CLOSED
      )
      ERR_GATE_CLOSED
    )
  )
)

(define-public (set-customs-clearance (container-id (string-ascii 20)) (cleared bool))
  (begin
    (asserts! (is-authorized tx-sender u4) ERR_UNAUTHORIZED)
    (match (map-get? containers { container-id: container-id })
      container-data
      (begin
        (map-set containers { container-id: container-id }
          (merge container-data { customs-cleared: cleared })
        )
        (ok true)
      )
      ERR_CONTAINER_NOT_FOUND
    )
  )
)

(define-public (release-container (container-id (string-ascii 20)))
  (begin
    (asserts! (is-authorized tx-sender u4) ERR_UNAUTHORIZED)
    (match (map-get? containers { container-id: container-id })
      container-data
      (if (and (get gate-pass container-data) (get customs-cleared container-data))
        (begin
          (map-set containers { container-id: container-id }
            (merge container-data {
              status: STATUS_DEPARTED,
              departure-time: (some block-height)
            })
          )
          ;; Update berth occupancy if container was at berth
          (match (get berth-assignment container-data)
            berth-id (update-berth-occupancy berth-id -1)
            true
          )
          (ok true)
        )
        ERR_INVALID_MOVEMENT
      )
      ERR_CONTAINER_NOT_FOUND
    )
  )
)

;; read only functions
(define-read-only (get-container-info (container-id (string-ascii 20)))
  (map-get? containers { container-id: container-id })
)

(define-read-only (get-berth-info (berth-id (string-ascii 20)))
  (map-get? berths { berth-id: berth-id })
)

(define-read-only (get-movement-info (movement-id uint))
  (map-get? movements { movement-id: movement-id })
)

(define-read-only (get-gate-status (gate-id (string-ascii 10)))
  (map-get? gate-operations { gate-id: gate-id })
)

(define-read-only (get-port-statistics)
  (ok {
    total-containers: (var-get total-containers),
    port-capacity: (var-get port-capacity),
    emergency-status: (var-get emergency-status),
    next-movement-id: (var-get next-movement-id)
  })
)
