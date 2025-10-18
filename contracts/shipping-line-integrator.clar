;; title: shipping-line-integrator
;; Smart contract for integrating with shipping line operations
;; Manages vessel scheduling, cargo manifests, booking management, and billing coordination

;; constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u200))
(define-constant ERR_VESSEL_NOT_FOUND (err u201))
(define-constant ERR_VESSEL_EXISTS (err u202))
(define-constant ERR_BOOKING_NOT_FOUND (err u203))
(define-constant ERR_BOOKING_EXISTS (err u204))
(define-constant ERR_INVALID_SCHEDULE (err u205))
(define-constant ERR_BERTH_CONFLICT (err u206))
(define-constant ERR_CAPACITY_EXCEEDED (err u207))
(define-constant ERR_PAYMENT_REQUIRED (err u208))
(define-constant ERR_MANIFEST_SEALED (err u209))
(define-constant ERR_INVALID_STATUS (err u210))

;; Vessel status constants
(define-constant VESSEL_SCHEDULED u1)
(define-constant VESSEL_ARRIVED u2)
(define-constant VESSEL_DOCKED u3)
(define-constant VESSEL_LOADING u4)
(define-constant VESSEL_UNLOADING u5)
(define-constant VESSEL_DEPARTED u6)
(define-constant VESSEL_DELAYED u7)

;; Booking status constants
(define-constant BOOKING_CONFIRMED u1)
(define-constant BOOKING_PENDING u2)
(define-constant BOOKING_CANCELLED u3)
(define-constant BOOKING_COMPLETED u4)

;; data maps
(define-map vessels
  { vessel-id: (string-ascii 30) }
  {
    shipping-line: principal,
    vessel-name: (string-ascii 50),
    imo-number: (string-ascii 20),
    capacity-teu: uint,
    current-load: uint,
    status: uint,
    berth-assignment: (optional (string-ascii 20)),
    eta: uint,
    etd: (optional uint),
    actual-arrival: (optional uint),
    actual-departure: (optional uint),
    captain: (string-ascii 50),
    flag-state: (string-ascii 30),
    last-port: (string-ascii 50),
    next-port: (string-ascii 50),
    priority: uint
  }
)

(define-map bookings
  { booking-id: (string-ascii 25) }
  {
    shipper: principal,
    shipping-line: principal,
    vessel-id: (string-ascii 30),
    container-count: uint,
    cargo-weight: uint,
    cargo-type: (string-ascii 30),
    status: uint,
    booking-date: uint,
    loading-port: (string-ascii 50),
    discharge-port: (string-ascii 50),
    freight-rate: uint,
    payment-status: bool,
    special-requirements: (optional (string-ascii 100)),
    documents-complete: bool
  }
)

(define-map cargo-manifests
  { manifest-id: (string-ascii 25) }
  {
    vessel-id: (string-ascii 30),
    shipping-line: principal,
    total-containers: uint,
    total-weight: uint,
    dangerous-cargo: bool,
    customs-declared: bool,
    manifest-sealed: bool,
    created-date: uint,
    port-of-loading: (string-ascii 50),
    port-of-discharge: (string-ascii 50),
    bill-of-lading-count: uint
  }
)

(define-map shipping-lines
  { line-principal: principal }
  {
    company-name: (string-ascii 50),
    registration-number: (string-ascii 30),
    credit-rating: uint,
    active-vessels: uint,
    total-bookings: uint,
    payment-terms: uint,
    approved: bool,
    last-activity: uint
  }
)

(define-map berth-schedules
  { schedule-id: uint }
  {
    berth-id: (string-ascii 20),
    vessel-id: (string-ascii 30),
    scheduled-arrival: uint,
    scheduled-departure: uint,
    actual-arrival: (optional uint),
    actual-departure: (optional uint),
    operation-type: (string-ascii 20),
    priority: uint,
    confirmed: bool
  }
)

(define-map billing-records
  { billing-id: uint }
  {
    shipping-line: principal,
    vessel-id: (string-ascii 30),
    service-type: (string-ascii 30),
    amount: uint,
    currency: (string-ascii 10),
    billing-date: uint,
    due-date: uint,
    paid: bool,
    payment-date: (optional uint),
    invoice-reference: (string-ascii 30)
  }
)

(define-map authorized-agents
  { agent: principal }
  { shipping-line: principal, permissions: uint, active: bool }
)

;; data vars
(define-data-var next-schedule-id uint u1)
(define-data-var next-billing-id uint u1)
(define-data-var port-operational bool true)
(define-data-var total-vessels-processed uint u0)
(define-data-var current-vessels-in-port uint u0)

;; private functions
(define-private (is-authorized-agent (agent principal) (shipping-line principal))
  (match (map-get? authorized-agents { agent: agent })
    agent-data (and (get active agent-data) (is-eq (get shipping-line agent-data) shipping-line))
    false
  )
)

(define-private (is-shipping-line-approved (line principal))
  (match (map-get? shipping-lines { line-principal: line })
    line-data (get approved line-data)
    false
  )
)

(define-private (calculate-vessel-priority (capacity uint) (cargo-type (string-ascii 30)))
  (if (is-eq cargo-type "hazardous")
    u10
    (if (> capacity u5000)
      u8
      u5
    )
  )
)

(define-private (check-berth-availability (berth-id (string-ascii 20)) (arrival uint) (departure uint))
  ;; Simplified availability check - in production would check against all schedules
  (< arrival departure)
)

(define-private (calculate-port-fees (vessel-capacity uint) (stay-duration uint))
  (+ (* vessel-capacity u10) (* stay-duration u50))
)

;; public functions

;; Shipping line management
(define-public (register-shipping-line
  (company-name (string-ascii 50))
  (registration-number (string-ascii 30))
  (credit-rating uint)
)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (map-set shipping-lines
      { line-principal: tx-sender }
      {
        company-name: company-name,
        registration-number: registration-number,
        credit-rating: credit-rating,
        active-vessels: u0,
        total-bookings: u0,
        payment-terms: u30,
        approved: true,
        last-activity: block-height
      }
    )
    (ok true)
  )
)

(define-public (add-authorized-agent (agent principal) (permissions uint))
  (begin
    (asserts! (is-shipping-line-approved tx-sender) ERR_UNAUTHORIZED)
    (map-set authorized-agents
      { agent: agent }
      { shipping-line: tx-sender, permissions: permissions, active: true }
    )
    (ok true)
  )
)

;; Vessel management
(define-public (register-vessel
  (vessel-id (string-ascii 30))
  (vessel-name (string-ascii 50))
  (imo-number (string-ascii 20))
  (capacity-teu uint)
  (captain (string-ascii 50))
  (flag-state (string-ascii 30))
)
  (begin
    (asserts! (is-shipping-line-approved tx-sender) ERR_UNAUTHORIZED)
    (asserts! (is-none (map-get? vessels { vessel-id: vessel-id })) ERR_VESSEL_EXISTS)
    (map-set vessels
      { vessel-id: vessel-id }
      {
        shipping-line: tx-sender,
        vessel-name: vessel-name,
        imo-number: imo-number,
        capacity-teu: capacity-teu,
        current-load: u0,
        status: VESSEL_SCHEDULED,
        berth-assignment: none,
        eta: u0,
        etd: none,
        actual-arrival: none,
        actual-departure: none,
        captain: captain,
        flag-state: flag-state,
        last-port: "",
        next-port: "",
        priority: (calculate-vessel-priority capacity-teu "general")
      }
    )
    ;; Update shipping line vessel count
    (match (map-get? shipping-lines { line-principal: tx-sender })
      line-data
      (map-set shipping-lines { line-principal: tx-sender }
        (merge line-data { active-vessels: (+ (get active-vessels line-data) u1) })
      )
      true
    )
    (ok vessel-id)
  )
)

(define-public (schedule-vessel-arrival
  (vessel-id (string-ascii 30))
  (eta uint)
  (etd uint)
  (berth-id (string-ascii 20))
  (last-port (string-ascii 50))
  (next-port (string-ascii 50))
)
  (begin
    (asserts! (or (is-shipping-line-approved tx-sender) (is-authorized-agent tx-sender tx-sender)) ERR_UNAUTHORIZED)
    (match (map-get? vessels { vessel-id: vessel-id })
      vessel-data
      (if (check-berth-availability berth-id eta etd)
        (let (
          (schedule-id (var-get next-schedule-id))
        )
          (map-set vessels { vessel-id: vessel-id }
            (merge vessel-data {
              eta: eta,
              etd: (some etd),
              berth-assignment: (some berth-id),
              last-port: last-port,
              next-port: next-port,
              status: VESSEL_SCHEDULED
            })
          )
          (map-set berth-schedules
            { schedule-id: schedule-id }
            {
              berth-id: berth-id,
              vessel-id: vessel-id,
              scheduled-arrival: eta,
              scheduled-departure: etd,
              actual-arrival: none,
              actual-departure: none,
              operation-type: "loading-unloading",
              priority: (get priority vessel-data),
              confirmed: true
            }
          )
          (var-set next-schedule-id (+ schedule-id u1))
          (ok schedule-id)
        )
        ERR_BERTH_CONFLICT
      )
      ERR_VESSEL_NOT_FOUND
    )
  )
)

(define-public (update-vessel-status (vessel-id (string-ascii 30)) (new-status uint))
  (begin
    (asserts! (or (is-shipping-line-approved tx-sender) (is-authorized-agent tx-sender tx-sender)) ERR_UNAUTHORIZED)
    (match (map-get? vessels { vessel-id: vessel-id })
      vessel-data
      (begin
        (map-set vessels { vessel-id: vessel-id }
          (merge vessel-data { status: new-status })
        )
        ;; Update port vessel count based on status
        (if (is-eq new-status VESSEL_ARRIVED)
          (var-set current-vessels-in-port (+ (var-get current-vessels-in-port) u1))
          (if (is-eq new-status VESSEL_DEPARTED)
            (begin
              (var-set current-vessels-in-port (- (var-get current-vessels-in-port) u1))
              (var-set total-vessels-processed (+ (var-get total-vessels-processed) u1))
            )
            true
          )
        )
        (ok true)
      )
      ERR_VESSEL_NOT_FOUND
    )
  )
)

;; Booking management
(define-public (create-booking
  (booking-id (string-ascii 25))
  (vessel-id (string-ascii 30))
  (container-count uint)
  (cargo-weight uint)
  (cargo-type (string-ascii 30))
  (loading-port (string-ascii 50))
  (discharge-port (string-ascii 50))
  (freight-rate uint)
)
  (begin
    (asserts! (is-shipping-line-approved tx-sender) ERR_UNAUTHORIZED)
    (asserts! (is-none (map-get? bookings { booking-id: booking-id })) ERR_BOOKING_EXISTS)
    (asserts! (is-some (map-get? vessels { vessel-id: vessel-id })) ERR_VESSEL_NOT_FOUND)
    (map-set bookings
      { booking-id: booking-id }
      {
        shipper: tx-sender,
        shipping-line: tx-sender,
        vessel-id: vessel-id,
        container-count: container-count,
        cargo-weight: cargo-weight,
        cargo-type: cargo-type,
        status: BOOKING_CONFIRMED,
        booking-date: block-height,
        loading-port: loading-port,
        discharge-port: discharge-port,
        freight-rate: freight-rate,
        payment-status: false,
        special-requirements: none,
        documents-complete: false
      }
    )
    ;; Update shipping line booking count
    (match (map-get? shipping-lines { line-principal: tx-sender })
      line-data
      (map-set shipping-lines { line-principal: tx-sender }
        (merge line-data { total-bookings: (+ (get total-bookings line-data) u1) })
      )
      true
    )
    (ok booking-id)
  )
)

(define-public (update-booking-status (booking-id (string-ascii 25)) (new-status uint))
  (begin
    (asserts! (is-shipping-line-approved tx-sender) ERR_UNAUTHORIZED)
    (match (map-get? bookings { booking-id: booking-id })
      booking-data
      (begin
        (map-set bookings { booking-id: booking-id }
          (merge booking-data { status: new-status })
        )
        (ok true)
      )
      ERR_BOOKING_NOT_FOUND
    )
  )
)

;; Cargo manifest management
(define-public (create-cargo-manifest
  (manifest-id (string-ascii 25))
  (vessel-id (string-ascii 30))
  (total-containers uint)
  (total-weight uint)
  (dangerous-cargo bool)
  (port-of-loading (string-ascii 50))
  (port-of-discharge (string-ascii 50))
)
  (begin
    (asserts! (is-shipping-line-approved tx-sender) ERR_UNAUTHORIZED)
    (asserts! (is-some (map-get? vessels { vessel-id: vessel-id })) ERR_VESSEL_NOT_FOUND)
    (map-set cargo-manifests
      { manifest-id: manifest-id }
      {
        vessel-id: vessel-id,
        shipping-line: tx-sender,
        total-containers: total-containers,
        total-weight: total-weight,
        dangerous-cargo: dangerous-cargo,
        customs-declared: false,
        manifest-sealed: false,
        created-date: block-height,
        port-of-loading: port-of-loading,
        port-of-discharge: port-of-discharge,
        bill-of-lading-count: u0
      }
    )
    (ok manifest-id)
  )
)

(define-public (seal-manifest (manifest-id (string-ascii 25)))
  (begin
    (asserts! (is-shipping-line-approved tx-sender) ERR_UNAUTHORIZED)
    (match (map-get? cargo-manifests { manifest-id: manifest-id })
      manifest-data
      (if (not (get manifest-sealed manifest-data))
        (begin
          (map-set cargo-manifests { manifest-id: manifest-id }
            (merge manifest-data { manifest-sealed: true })
          )
          (ok true)
        )
        ERR_MANIFEST_SEALED
      )
      ERR_BOOKING_NOT_FOUND
    )
  )
)

;; Billing functions
(define-public (generate-port-bill
  (vessel-id (string-ascii 30))
  (service-type (string-ascii 30))
  (amount uint)
  (currency (string-ascii 10))
  (due-days uint)
)
  (let (
    (billing-id (var-get next-billing-id))
  )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (is-some (map-get? vessels { vessel-id: vessel-id })) ERR_VESSEL_NOT_FOUND)
    (map-set billing-records
      { billing-id: billing-id }
      {
        shipping-line: tx-sender,
        vessel-id: vessel-id,
        service-type: service-type,
        amount: amount,
        currency: currency,
        billing-date: block-height,
        due-date: (+ block-height (* due-days u144)), ;; Approximate blocks per day
        paid: false,
        payment-date: none,
        invoice-reference: ""
      }
    )
    (var-set next-billing-id (+ billing-id u1))
    (ok billing-id)
  )
)

(define-public (record-payment (billing-id uint))
  (begin
    (asserts! (is-shipping-line-approved tx-sender) ERR_UNAUTHORIZED)
    (match (map-get? billing-records { billing-id: billing-id })
      bill-data
      (if (not (get paid bill-data))
        (begin
          (map-set billing-records { billing-id: billing-id }
            (merge bill-data {
              paid: true,
              payment-date: (some block-height)
            })
          )
          (ok true)
        )
        (ok false)
      )
      ERR_BOOKING_NOT_FOUND
    )
  )
)

;; read only functions
(define-read-only (get-vessel-info (vessel-id (string-ascii 30)))
  (map-get? vessels { vessel-id: vessel-id })
)

(define-read-only (get-booking-info (booking-id (string-ascii 25)))
  (map-get? bookings { booking-id: booking-id })
)

(define-read-only (get-manifest-info (manifest-id (string-ascii 25)))
  (map-get? cargo-manifests { manifest-id: manifest-id })
)

(define-read-only (get-shipping-line-info (line-principal principal))
  (map-get? shipping-lines { line-principal: line-principal })
)

(define-read-only (get-berth-schedule (schedule-id uint))
  (map-get? berth-schedules { schedule-id: schedule-id })
)

(define-read-only (get-billing-record (billing-id uint))
  (map-get? billing-records { billing-id: billing-id })
)

(define-read-only (get-port-operations-summary)
  (ok {
    port-operational: (var-get port-operational),
    total-vessels-processed: (var-get total-vessels-processed),
    current-vessels-in-port: (var-get current-vessels-in-port),
    next-schedule-id: (var-get next-schedule-id),
    next-billing-id: (var-get next-billing-id)
  })
)
