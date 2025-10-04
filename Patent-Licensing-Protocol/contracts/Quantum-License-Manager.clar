;; Quantum IP Licensing Platform Smart Contract
;; Decentralized marketplace enabling quantum technology researchers and enterprises
;; to register intellectual property, establish licensing agreements, and automate
;; royalty payments through blockchain-based smart contracts with transparent tracking

;; Contract administrator initialization
(define-constant admin-principal tx-sender)

;; Error codes for operation validation and access control
(define-constant ERR-UNAUTHORIZED-ACCESS (err u100))
(define-constant ERR-IP-NOT-FOUND (err u101))
(define-constant ERR-DUPLICATE-REGISTRATION (err u102))
(define-constant ERR-INVALID-PARAMETERS (err u103))
(define-constant ERR-CONTRACT-EXPIRED (err u104))
(define-constant ERR-INSUFFICIENT-FUNDS (err u105))
(define-constant ERR-INVALID-DURATION (err u106))
(define-constant ERR-INACTIVE-CONTRACT (err u107))

;; Platform configuration limits and thresholds
(define-constant max-royalty-rate u10000) ;; 100% in basis points
(define-constant max-commission-rate u1000) ;; 10% in basis points
(define-constant max-license-duration u525600) ;; ~1 year in blocks
(define-constant max-usage-amount u1000000000)
(define-constant min-value u1)
(define-constant max-title-length u100)
(define-constant max-description-length u500)

;; Platform state management variables
(define-data-var platform-active bool true)
(define-data-var total-ip-registered uint u0)
(define-data-var total-licenses-active uint u0)
(define-data-var platform-fee-rate uint u250) ;; 2.5% default commission

;; Unique identifier generators for platform entities
(define-data-var next-ip-id uint u1)
(define-data-var next-license-id uint u1)
(define-data-var next-payment-id uint u1)

;; Intellectual property registry storing quantum technology details
(define-map ip-registry
  { ip-id: uint }
  {
    owner: principal,
    title: (string-ascii 100),
    description: (string-ascii 500),
    license-fee: uint,
    royalty-rate: uint,
    is-available: bool,
    registered-at: uint
  }
)

;; License agreement registry tracking active and historical licenses
(define-map license-registry
  { license-id: uint }
  {
    ip-ref: uint,
    licensee: principal,
    licensor: principal,
    start-block: uint,
    end-block: uint,
    payment-amount: uint,
    royalty-rate: uint,
    is-active: bool,
    created-at: uint
  }
)

;; Payment transaction registry for royalty tracking and auditing
(define-map payment-registry
  { payment-id: uint }
  {
    license-ref: uint,
    payer: principal,
    recipient: principal,
    amount: uint,
    processed-at: uint,
    ip-ref: uint
  }
)

;; Ownership verification mapping for IP access control
(define-map ownership-registry
  { owner: principal, ip-ref: uint }
  { is-owner: bool }
)

;; Access authorization mapping for licensee permissions
(define-map access-registry
  { user: principal, ip-ref: uint }
  { license-ref: uint, has-access: bool }
)

;; Register new quantum technology intellectual property on the platform
;; Creates IP record with owner details, pricing, and royalty terms
(define-public (register-ip 
    (title (string-ascii 100))
    (description (string-ascii 500))
    (license-fee uint)
    (royalty-rate uint))
  (let ((new-id (var-get next-ip-id)))
    ;; Validate platform is operational
    (asserts! (var-get platform-active) ERR-UNAUTHORIZED-ACCESS)
    ;; Ensure license fee meets minimum threshold
    (asserts! (> license-fee min-value) ERR-INVALID-PARAMETERS)
    ;; Verify royalty rate within acceptable range
    (asserts! (<= royalty-rate max-royalty-rate) ERR-INVALID-PARAMETERS)
    ;; Validate title length constraints
    (asserts! (and (> (len title) u0) 
                   (<= (len title) max-title-length)) ERR-INVALID-PARAMETERS)
    ;; Validate description length constraints
    (asserts! (and (> (len description) u0) 
                   (<= (len description) max-description-length)) ERR-INVALID-PARAMETERS)
    
    ;; Store IP details in registry
    (map-set ip-registry
      { ip-id: new-id }
      {
        owner: tx-sender,
        title: title,
        description: description,
        license-fee: license-fee,
        royalty-rate: royalty-rate,
        is-available: true,
        registered-at: block-height
      })
    
    ;; Establish ownership record
    (map-set ownership-registry
      { owner: tx-sender, ip-ref: new-id }
      { is-owner: true })
    
    ;; Increment counters for next registration
    (var-set next-ip-id (+ new-id u1))
    (var-set total-ip-registered (+ (var-get total-ip-registered) u1))
    
    ;; Emit registration event for tracking
    (print {
      event: "ip-registered",
      ip-id: new-id,
      owner: tx-sender,
      title: title,
      fee: license-fee,
      royalty: royalty-rate
    })
    
    (ok new-id)))

;; Update licensing terms for existing IP owned by caller
;; Allows owner to modify pricing, royalty rates, and availability
(define-public (update-ip-terms 
    (ip-id uint)
    (new-fee uint)
    (new-royalty uint)
    (is-available bool))
  (let ((ip-data (unwrap! (map-get? ip-registry 
    { ip-id: ip-id }) ERR-IP-NOT-FOUND)))
    ;; Verify platform operational status
    (asserts! (var-get platform-active) ERR-UNAUTHORIZED-ACCESS)
    ;; Validate IP identifier bounds
    (asserts! (> ip-id min-value) ERR-INVALID-PARAMETERS)
    (asserts! (< ip-id (var-get next-ip-id)) ERR-IP-NOT-FOUND)
    ;; Confirm caller is IP owner
    (asserts! (is-eq tx-sender (get owner ip-data)) ERR-UNAUTHORIZED-ACCESS)
    ;; Validate new fee amount
    (asserts! (> new-fee min-value) ERR-INVALID-PARAMETERS)
    ;; Validate new royalty rate
    (asserts! (<= new-royalty max-royalty-rate) ERR-INVALID-PARAMETERS)
    
    ;; Apply updates to IP record
    (map-set ip-registry
      { ip-id: ip-id }
      (merge ip-data {
        license-fee: new-fee,
        royalty-rate: new-royalty,
        is-available: is-available
      }))
    
    ;; Emit update event
    (print {
      event: "ip-terms-updated",
      ip-id: ip-id,
      updater: tx-sender,
      new-fee: new-fee,
      new-royalty: new-royalty,
      available: is-available
    })
    
    (ok true)))

;; Create new license agreement for quantum technology IP
;; Transfers initial payment and establishes licensee access rights
(define-public (create-license 
    (ip-id uint) 
    (duration uint))
  (let (
    (ip-data (unwrap! (map-get? ip-registry 
      { ip-id: ip-id }) ERR-IP-NOT-FOUND))
    (new-license-id (var-get next-license-id))
    (expiry-block (+ block-height duration))
    (total-payment (get license-fee ip-data))
    (commission (/ (* total-payment (var-get platform-fee-rate)) u10000))
    (owner-payment (- total-payment commission))
  )
    ;; Verify platform is operational
    (asserts! (var-get platform-active) ERR-UNAUTHORIZED-ACCESS)
    ;; Validate IP identifier
    (asserts! (> ip-id min-value) ERR-INVALID-PARAMETERS)
    (asserts! (< ip-id (var-get next-ip-id)) ERR-IP-NOT-FOUND)
    ;; Validate license duration
    (asserts! (and (> duration min-value) 
                   (< duration max-license-duration)) ERR-INVALID-DURATION)
    ;; Ensure IP is available for licensing
    (asserts! (get is-available ip-data) ERR-INACTIVE-CONTRACT)
    ;; Prevent self-licensing
    (asserts! (not (is-eq tx-sender (get owner ip-data))) ERR-UNAUTHORIZED-ACCESS)
    ;; Check for existing license
    (asserts! (is-none (map-get? access-registry
      { user: tx-sender, ip-ref: ip-id })) ERR-DUPLICATE-REGISTRATION)
    
    ;; Transfer license fee to contract
    (try! (stx-transfer? total-payment tx-sender (as-contract tx-sender)))
    ;; Forward owner payment minus commission
    (try! (as-contract (stx-transfer? owner-payment tx-sender 
      (get owner ip-data))))
    
    ;; Create license record
    (map-set license-registry
      { license-id: new-license-id }
      {
        ip-ref: ip-id,
        licensee: tx-sender,
        licensor: (get owner ip-data),
        start-block: block-height,
        end-block: expiry-block,
        payment-amount: total-payment,
        royalty-rate: (get royalty-rate ip-data),
        is-active: true,
        created-at: block-height
      })
    
    ;; Grant access to licensee
    (map-set access-registry
      { user: tx-sender, ip-ref: ip-id }
      { license-ref: new-license-id, has-access: true })
    
    ;; Update platform counters
    (var-set next-license-id (+ new-license-id u1))
    (var-set total-licenses-active (+ (var-get total-licenses-active) u1))
    
    ;; Emit license creation event
    (print {
      event: "license-created",
      license-id: new-license-id,
      ip-id: ip-id,
      licensee: tx-sender,
      licensor: (get owner ip-data),
      payment: total-payment,
      expiry: expiry-block
    })
    
    (ok new-license-id)))

;; Terminate existing license agreement before expiration
;; Callable by either licensor or licensee
(define-public (terminate-license (license-id uint))
  (let ((license-data (unwrap! (map-get? license-registry 
    { license-id: license-id }) ERR-IP-NOT-FOUND)))
    ;; Verify platform operational
    (asserts! (var-get platform-active) ERR-UNAUTHORIZED-ACCESS)
    ;; Validate license identifier
    (asserts! (> license-id min-value) ERR-INVALID-PARAMETERS)
    (asserts! (< license-id (var-get next-license-id)) ERR-IP-NOT-FOUND)
    ;; Confirm caller is party to license
    (asserts! (or (is-eq tx-sender (get licensor license-data))
                  (is-eq tx-sender (get licensee license-data))) ERR-UNAUTHORIZED-ACCESS)
    ;; Ensure license is currently active
    (asserts! (get is-active license-data) ERR-INACTIVE-CONTRACT)
    
    ;; Deactivate license record
    (map-set license-registry
      { license-id: license-id }
      (merge license-data { is-active: false }))
    
    ;; Revoke licensee access
    (map-set access-registry
      { user: (get licensee license-data), 
        ip-ref: (get ip-ref license-data) }
      { license-ref: license-id, has-access: false })
    
    ;; Emit termination event
    (print {
      event: "license-terminated",
      license-id: license-id,
      terminator: tx-sender
    })
    
    (ok true)))

;; Process usage-based royalty payment from licensee to IP owner
;; Calculates royalty based on usage volume and agreed rate
(define-public (pay-royalty 
    (license-id uint) 
    (usage-volume uint))
  (let (
    (license-data (unwrap! (map-get? license-registry 
      { license-id: license-id }) ERR-IP-NOT-FOUND))
    (new-payment-id (var-get next-payment-id))
    (royalty-amount (/ (* usage-volume 
      (get royalty-rate license-data)) u10000))
    (commission (/ (* royalty-amount (var-get platform-fee-rate)) u10000))
    (owner-amount (- royalty-amount commission))
  )
    ;; Verify platform active
    (asserts! (var-get platform-active) ERR-UNAUTHORIZED-ACCESS)
    ;; Validate license identifier
    (asserts! (> license-id min-value) ERR-INVALID-PARAMETERS)
    (asserts! (< license-id (var-get next-license-id)) ERR-IP-NOT-FOUND)
    ;; Validate usage volume
    (asserts! (and (> usage-volume min-value) 
                   (< usage-volume max-usage-amount)) ERR-INVALID-PARAMETERS)
    ;; Ensure license is active
    (asserts! (get is-active license-data) ERR-INACTIVE-CONTRACT)
    ;; Confirm caller is licensee
    (asserts! (is-eq tx-sender (get licensee license-data)) ERR-UNAUTHORIZED-ACCESS)
    ;; Verify license not expired
    (asserts! (<= block-height (get end-block license-data)) ERR-CONTRACT-EXPIRED)
    ;; Ensure calculated royalty is positive
    (asserts! (> royalty-amount min-value) ERR-INVALID-PARAMETERS)
    
    ;; Transfer royalty to contract
    (try! (stx-transfer? royalty-amount tx-sender (as-contract tx-sender)))
    ;; Forward owner payment minus commission
    (try! (as-contract (stx-transfer? owner-amount tx-sender 
      (get licensor license-data))))
    
    ;; Record payment transaction
    (map-set payment-registry
      { payment-id: new-payment-id }
      {
        license-ref: license-id,
        payer: tx-sender,
        recipient: (get licensor license-data),
        amount: royalty-amount,
        processed-at: block-height,
        ip-ref: (get ip-ref license-data)
      })
    
    ;; Increment payment counter
    (var-set next-payment-id (+ new-payment-id u1))
    
    ;; Emit payment event
    (print {
      event: "royalty-paid",
      payment-id: new-payment-id,
      license-id: license-id,
      payer: tx-sender,
      recipient: (get licensor license-data),
      amount: royalty-amount,
      usage: usage-volume
    })
    
    (ok new-payment-id)))

;; Retrieve complete IP details by identifier
(define-read-only (get-ip-details (ip-id uint))
  (map-get? ip-registry { ip-id: ip-id }))

;; Retrieve complete license details by identifier
(define-read-only (get-license-details (license-id uint))
  (map-get? license-registry { license-id: license-id }))

;; Retrieve payment transaction details by identifier
(define-read-only (get-payment-details (payment-id uint))
  (map-get? payment-registry { payment-id: payment-id }))

;; Check if license is currently active and not expired
(define-read-only (is-license-valid (license-id uint))
  (match (map-get? license-registry { license-id: license-id })
    license-data (and (get is-active license-data)
                      (<= block-height (get end-block license-data)))
    false))

;; Retrieve user access details for specific IP
(define-read-only (get-access-details 
    (user principal) 
    (ip-id uint))
  (map-get? access-registry 
    { user: user, ip-ref: ip-id }))

;; Verify if user has valid active access to IP
(define-read-only (has-valid-access 
    (user principal) 
    (ip-id uint))
  (match (map-get? access-registry 
    { user: user, ip-ref: ip-id })
    access-data (match (map-get? license-registry 
      { license-id: (get license-ref access-data) })
              license-data (and (get is-active license-data)
                                (<= block-height (get end-block license-data)))
              false)
    false))

;; Get comprehensive platform statistics and operational status
(define-read-only (get-platform-stats)
  {
    total-ip: (var-get total-ip-registered),
    total-licenses: (var-get total-licenses-active),
    fee-rate: (var-get platform-fee-rate),
    is-active: (var-get platform-active),
    current-block: block-height
  })

;; Update platform commission rate (admin only)
(define-public (set-commission-rate (new-rate uint))
  (begin
    ;; Verify admin access
    (asserts! (is-eq tx-sender admin-principal) ERR-UNAUTHORIZED-ACCESS)
    ;; Validate rate within limits
    (asserts! (<= new-rate max-commission-rate) ERR-INVALID-PARAMETERS)
    ;; Apply new rate
    (var-set platform-fee-rate new-rate)
    ;; Emit configuration event
    (print { event: "commission-updated", rate: new-rate })
    (ok true)))

;; Toggle platform operational status (admin only)
(define-public (toggle-platform-status)
  (begin
    ;; Verify admin access
    (asserts! (is-eq tx-sender admin-principal) ERR-UNAUTHORIZED-ACCESS)
    ;; Toggle status flag
    (var-set platform-active (not (var-get platform-active)))
    ;; Emit status event
    (print { event: "status-toggled", 
             is-active: (var-get platform-active) })
    (ok (var-get platform-active))))

;; Withdraw accumulated platform fees (admin only)
(define-public (withdraw-fees (amount uint))
  (begin
    ;; Verify admin access
    (asserts! (is-eq tx-sender admin-principal) ERR-UNAUTHORIZED-ACCESS)
    ;; Validate withdrawal amount
    (asserts! (> amount min-value) ERR-INVALID-PARAMETERS)
    ;; Transfer fees to admin
    (try! (as-contract (stx-transfer? amount tx-sender admin-principal)))
    ;; Emit withdrawal event
    (print { event: "fees-withdrawn", amount: amount })
    (ok true)))