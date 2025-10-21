;; PublicTransportationTicketing - Fare Calculator Contract
;; Unified public transportation ticketing system with usage-based pricing and automatic transfers

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u1000))
(define-constant ERR_INVALID_SYSTEM (err u1001))
(define-constant ERR_INVALID_FARE (err u1002))
(define-constant ERR_INSUFFICIENT_BALANCE (err u1003))
(define-constant ERR_TRIP_NOT_FOUND (err u1004))
(define-constant ERR_INVALID_TRANSFER (err u1005))
(define-constant ERR_SYSTEM_EXISTS (err u1006))
(define-constant ERR_INVALID_ZONE (err u1007))
(define-constant TRANSFER_WINDOW u12)
(define-constant MAX_TRANSFER_DISCOUNT u50)

;; Data Maps and Variables
(define-map transit-systems
  { system-id: uint }
  {
    name: (string-ascii 50),
    operator: principal,
    base-fare: uint,
    per-zone-fare: uint,
    active: bool
  }
)

(define-map user-accounts
  { user: principal }
  {
    balance: uint,
    total-trips: uint,
    monthly-trips: uint,
    last-trip-block: uint,
    discount-tier: uint
  }
)

(define-map trip-records
  { trip-id: uint }
  {
    user: principal,
    system-id: uint,
    start-zone: uint,
    end-zone: uint,
    fare-paid: uint,
    timestamp: uint,
    transfer-eligible: bool
  }
)

(define-map transfer-rules
  { from-system: uint, to-system: uint }
  {
    discount-percent: uint,
    time-limit: uint,
    active: bool
  }
)

(define-data-var next-system-id uint u1)
(define-data-var next-trip-id uint u1)
(define-data-var total-revenue uint u0)

;; Private Functions
(define-private (calculate-zone-fare (system-id uint) (from-zone uint) (to-zone uint))
  (let ((system-data (unwrap! (map-get? transit-systems { system-id: system-id }) u0))
        (zone-diff (if (> from-zone to-zone) (- from-zone to-zone) (- to-zone from-zone))))
    (+ (get base-fare system-data) 
       (* (get per-zone-fare system-data) zone-diff))
  )
)

(define-private (get-volume-discount (user principal))
  (let ((account (default-to 
                  { balance: u0, total-trips: u0, monthly-trips: u0, 
                    last-trip-block: u0, discount-tier: u0 }
                  (map-get? user-accounts { user: user }))))
    (if (>= (get monthly-trips account) u50)
        u20
        (if (>= (get monthly-trips account) u20)
            u10
            (if (>= (get monthly-trips account) u10)
                u5
                u0
            )
        )
    )
  )
)

(define-private (apply-discounts (base-fare uint) (volume-discount uint) (transfer-discount uint))
  (let ((total-discount-raw (+ volume-discount transfer-discount))
        (total-discount (if (> total-discount-raw MAX_TRANSFER_DISCOUNT) 
                           MAX_TRANSFER_DISCOUNT 
                           total-discount-raw)))
    (- base-fare (/ (* base-fare total-discount) u100))
  )
)

;; Public Functions
(define-public (register-transit-system (name (string-ascii 50)) (base-fare uint) (per-zone-fare uint))
  (let ((system-id (var-get next-system-id)))
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (> base-fare u0) ERR_INVALID_FARE)
    (asserts! (is-none (map-get? transit-systems { system-id: system-id })) ERR_SYSTEM_EXISTS)
    
    (map-set transit-systems { system-id: system-id }
      {
        name: name,
        operator: tx-sender,
        base-fare: base-fare,
        per-zone-fare: per-zone-fare,
        active: true
      }
    )
    
    (var-set next-system-id (+ system-id u1))
    (ok system-id)
  )
)

(define-public (add-balance (amount uint))
  (let ((current-account (default-to 
                          { balance: u0, total-trips: u0, monthly-trips: u0, 
                            last-trip-block: u0, discount-tier: u0 }
                          (map-get? user-accounts { user: tx-sender }))))
    (asserts! (> amount u0) ERR_INVALID_FARE)
    
    (map-set user-accounts { user: tx-sender }
      {
        balance: (+ (get balance current-account) amount),
        total-trips: (get total-trips current-account),
        monthly-trips: (get monthly-trips current-account),
        last-trip-block: (get last-trip-block current-account),
        discount-tier: (get discount-tier current-account)
      }
    )
    (ok true)
  )
)

(define-public (calculate-fare (system-id uint) (from-zone uint) (to-zone uint))
  (let ((system-data (unwrap! (map-get? transit-systems { system-id: system-id }) ERR_INVALID_SYSTEM))
        (base-fare (calculate-zone-fare system-id from-zone to-zone))
        (volume-discount (get-volume-discount tx-sender))
        (final-fare (apply-discounts base-fare volume-discount u0)))
    
    (asserts! (get active system-data) ERR_INVALID_SYSTEM)
    (asserts! (and (> from-zone u0) (> to-zone u0)) ERR_INVALID_ZONE)
    
    (ok {
      base-fare: base-fare,
      volume-discount: volume-discount,
      transfer-discount: u0,
      final-fare: final-fare
    })
  )
)

(define-public (process-trip (system-id uint) (from-zone uint) (to-zone uint))
  (let ((fare-calc (unwrap! (calculate-fare system-id from-zone to-zone) ERR_INVALID_FARE))
        (final-fare (get final-fare fare-calc))
        (trip-id (var-get next-trip-id))
        (user-account (unwrap! (map-get? user-accounts { user: tx-sender }) ERR_INSUFFICIENT_BALANCE)))
    
    (asserts! (>= (get balance user-account) final-fare) ERR_INSUFFICIENT_BALANCE)
    
    (map-set user-accounts { user: tx-sender }
      {
        balance: (- (get balance user-account) final-fare),
        total-trips: (+ (get total-trips user-account) u1),
        monthly-trips: (+ (get monthly-trips user-account) u1),
        last-trip-block: stacks-block-height,
        discount-tier: (get discount-tier user-account)
      }
    )
    
    (map-set trip-records { trip-id: trip-id }
      {
        user: tx-sender,
        system-id: system-id,
        start-zone: from-zone,
        end-zone: to-zone,
        fare-paid: final-fare,
        timestamp: stacks-block-height,
        transfer-eligible: true
      }
    )
    
    (var-set next-trip-id (+ trip-id u1))
    (var-set total-revenue (+ (var-get total-revenue) final-fare))
    
    (ok {
      trip-id: trip-id,
      fare-paid: final-fare,
      new-balance: (- (get balance user-account) final-fare)
    })
  )
)

(define-public (set-transfer-rule (from-system uint) (to-system uint) (discount-percent uint) (time-limit uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (<= discount-percent MAX_TRANSFER_DISCOUNT) ERR_INVALID_TRANSFER)
    (asserts! (is-some (map-get? transit-systems { system-id: from-system })) ERR_INVALID_SYSTEM)
    (asserts! (is-some (map-get? transit-systems { system-id: to-system })) ERR_INVALID_SYSTEM)
    
    (map-set transfer-rules { from-system: from-system, to-system: to-system }
      {
        discount-percent: discount-percent,
        time-limit: time-limit,
        active: true
      }
    )
    (ok true)
  )
)

;; Read-only functions
(define-read-only (get-user-account (user principal))
  (map-get? user-accounts { user: user })
)

(define-read-only (get-transit-system (system-id uint))
  (map-get? transit-systems { system-id: system-id })
)

(define-read-only (get-trip-record (trip-id uint))
  (map-get? trip-records { trip-id: trip-id })
)

(define-read-only (get-total-revenue)
  (var-get total-revenue)
)

(define-read-only (get-next-system-id)
  (var-get next-system-id)
)

(define-read-only (get-transfer-rule (from-system uint) (to-system uint))
  (map-get? transfer-rules { from-system: from-system, to-system: to-system })
)

