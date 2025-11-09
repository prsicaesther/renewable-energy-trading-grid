;; Energy Trading Marketplace Contract
;; Enables peer-to-peer renewable energy trading with dynamic pricing and automated settlements

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-already-exists (err u105))
(define-constant err-listing-inactive (err u106))
(define-constant err-invalid-price (err u107))
(define-constant err-self-trade (err u108))

;; Data Variables
(define-data-var listing-nonce uint u0)
(define-data-var order-nonce uint u0)
(define-data-var total-energy-traded uint u0)
(define-data-var platform-fee-percentage uint u2) ;; 2% platform fee
(define-data-var base-price-per-kwh uint u100) ;; Base price in micro-STX

;; Data Maps

;; Energy producer profiles
(define-map producers
  principal
  {
    total-produced: uint,
    total-sold: uint,
    reputation-score: uint,
    is-verified: bool,
    meter-id: (string-ascii 64)
  }
)

;; Energy consumer profiles
(define-map consumers
  principal
  {
    total-consumed: uint,
    total-purchased: uint,
    balance: uint
  }
)

;; Energy listings
(define-map energy-listings
  uint ;; listing-id
  {
    seller: principal,
    energy-amount: uint, ;; in kWh
    price-per-kwh: uint,
    available-amount: uint,
    time-of-day: uint, ;; 0-23 hours
    is-active: bool,
    created-at: uint
  }
)

;; Energy orders
(define-map energy-orders
  uint ;; order-id
  {
    buyer: principal,
    seller: principal,
    listing-id: uint,
    energy-amount: uint,
    total-price: uint,
    timestamp: uint,
    status: (string-ascii 20)
  }
)

;; Grid load data for optimization
(define-map grid-load
  uint ;; hour of day (0-23)
  {
    demand-level: uint,
    supply-level: uint,
    peak-multiplier: uint
  }
)

;; Smart meter readings
(define-map meter-readings
  { owner: principal, timestamp: uint }
  {
    production: uint,
    consumption: uint,
    net-balance: int
  }
)

;; Read-only functions

(define-read-only (get-producer (address principal))
  (map-get? producers address)
)

(define-read-only (get-consumer (address principal))
  (map-get? consumers address)
)

(define-read-only (get-listing (listing-id uint))
  (map-get? energy-listings listing-id)
)

(define-read-only (get-order (order-id uint))
  (map-get? energy-orders order-id)
)

(define-read-only (get-total-energy-traded)
  (ok (var-get total-energy-traded))
)

(define-read-only (get-platform-fee-percentage)
  (ok (var-get platform-fee-percentage))
)

(define-read-only (calculate-dynamic-price (base-price uint) (time-of-day uint) (demand uint) (supply uint))
  (let
    (
      (peak-hours (or (and (>= time-of-day u7) (<= time-of-day u9)) 
                      (and (>= time-of-day u17) (<= time-of-day u21))))
      (peak-multiplier (if peak-hours u150 u100)) ;; 50% increase during peak hours
      (demand-supply-ratio (if (> supply u0) (/ (* demand u100) supply) u100))
      (adjusted-price (* base-price (/ (+ peak-multiplier demand-supply-ratio) u200)))
    )
    (ok adjusted-price)
  )
)

(define-read-only (get-grid-load (hour uint))
  (map-get? grid-load hour)
)

(define-read-only (get-meter-reading (owner principal) (timestamp uint))
  (map-get? meter-readings { owner: owner, timestamp: timestamp })
)

;; Public functions

;; Register as energy producer
(define-public (register-producer (meter-id (string-ascii 64)))
  (let
    ((existing-producer (map-get? producers tx-sender)))
    (if (is-some existing-producer)
      err-already-exists
      (begin
        (map-set producers tx-sender {
          total-produced: u0,
          total-sold: u0,
          reputation-score: u100,
          is-verified: false,
          meter-id: meter-id
        })
        (ok true)
      )
    )
  )
)

;; Register as energy consumer
(define-public (register-consumer)
  (let
    ((existing-consumer (map-get? consumers tx-sender)))
    (if (is-some existing-consumer)
      err-already-exists
      (begin
        (map-set consumers tx-sender {
          total-consumed: u0,
          total-purchased: u0,
          balance: u0
        })
        (ok true)
      )
    )
  )
)

;; Submit smart meter reading
(define-public (submit-meter-reading (production uint) (consumption uint))
  (let
    (
      (producer-data (unwrap! (map-get? producers tx-sender) err-not-found))
      (current-time stacks-block-height)
      (net-balance (- (to-int production) (to-int consumption)))
    )
    (map-set meter-readings
      { owner: tx-sender, timestamp: current-time }
      {
        production: production,
        consumption: consumption,
        net-balance: net-balance
      }
    )
    (map-set producers tx-sender
      (merge producer-data { total-produced: (+ (get total-produced producer-data) production) })
    )
    (ok true)
  )
)

;; Create energy listing
(define-public (create-listing (energy-amount uint) (price-per-kwh uint) (time-of-day uint))
  (let
    (
      (listing-id (var-get listing-nonce))
      (producer-data (unwrap! (map-get? producers tx-sender) err-not-found))
    )
    (asserts! (> energy-amount u0) err-invalid-amount)
    (asserts! (> price-per-kwh u0) err-invalid-price)
    (asserts! (<= time-of-day u23) err-invalid-amount)
    (map-set energy-listings listing-id {
      seller: tx-sender,
      energy-amount: energy-amount,
      price-per-kwh: price-per-kwh,
      available-amount: energy-amount,
      time-of-day: time-of-day,
      is-active: true,
      created-at: stacks-block-height
    })
    (var-set listing-nonce (+ listing-id u1))
    (ok listing-id)
  )
)

;; Purchase energy
(define-public (purchase-energy (listing-id uint) (energy-amount uint))
  (let
    (
      (listing (unwrap! (map-get? energy-listings listing-id) err-not-found))
      (order-id (var-get order-nonce))
      (total-price (* energy-amount (get price-per-kwh listing)))
      (platform-fee (/ (* total-price (var-get platform-fee-percentage)) u100))
      (seller-amount (- total-price platform-fee))
      (consumer-data (unwrap! (map-get? consumers tx-sender) err-not-found))
    )
    (asserts! (get is-active listing) err-listing-inactive)
    (asserts! (not (is-eq tx-sender (get seller listing))) err-self-trade)
    (asserts! (>= (get available-amount listing) energy-amount) err-insufficient-balance)
    (asserts! (> energy-amount u0) err-invalid-amount)
    
    ;; Update listing
    (map-set energy-listings listing-id
      (merge listing {
        available-amount: (- (get available-amount listing) energy-amount),
        is-active: (> (- (get available-amount listing) energy-amount) u0)
      })
    )
    
    ;; Create order record
    (map-set energy-orders order-id {
      buyer: tx-sender,
      seller: (get seller listing),
      listing-id: listing-id,
      energy-amount: energy-amount,
      total-price: total-price,
      timestamp: stacks-block-height,
      status: "completed"
    })
    
    ;; Update consumer stats
    (map-set consumers tx-sender
      (merge consumer-data {
        total-consumed: (+ (get total-consumed consumer-data) energy-amount),
        total-purchased: (+ (get total-purchased consumer-data) total-price)
      })
    )
    
    ;; Update global statistics
    (var-set total-energy-traded (+ (var-get total-energy-traded) energy-amount))
    (var-set order-nonce (+ order-id u1))
    
    (ok order-id)
  )
)

;; Cancel listing
(define-public (cancel-listing (listing-id uint))
  (let
    ((listing (unwrap! (map-get? energy-listings listing-id) err-not-found)))
    (asserts! (is-eq tx-sender (get seller listing)) err-unauthorized)
    (map-set energy-listings listing-id
      (merge listing { is-active: false })
    )
    (ok true)
  )
)

;; Update grid load data (contract owner only)
(define-public (update-grid-load (hour uint) (demand uint) (supply uint) (multiplier uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= hour u23) err-invalid-amount)
    (map-set grid-load hour {
      demand-level: demand,
      supply-level: supply,
      peak-multiplier: multiplier
    })
    (ok true)
  )
)

;; Verify producer (contract owner only)
(define-public (verify-producer (producer principal))
  (let
    ((producer-data (unwrap! (map-get? producers producer) err-not-found)))
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set producers producer
      (merge producer-data { is-verified: true })
    )
    (ok true)
  )
)

;; Update platform fee (contract owner only)
(define-public (set-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u10) err-invalid-amount) ;; Max 10% fee
    (var-set platform-fee-percentage new-fee)
    (ok true)
  )
)


;; title: energy-trading-marketplace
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

