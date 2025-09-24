;; Document Notary System
;; A comprehensive smart contract for secure document notarization and verification

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_NOT_FOUND (err u101))
(define-constant ERR_ALREADY_EXISTS (err u102))
(define-constant ERR_INVALID_NOTARY (err u103))
(define-constant ERR_DOCUMENT_NOT_FOUND (err u104))
(define-constant ERR_INSUFFICIENT_PAYMENT (err u105))
(define-constant ERR_INVALID_STATUS (err u106))
(define-constant ERR_CONTRACT_PAUSED (err u107))

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var next-document-id uint u1)
(define-data-var next-notary-id uint u1)
(define-data-var base-notarization-fee uint u1000000) ;; 1 STX in microSTX
(define-data-var contract-fee-percentage uint u5) ;; 5% contract fee

;; Data Maps

;; Notary Registry
(define-map notaries
  { notary-id: uint }
  {
    address: principal,
    name: (string-ascii 64),
    license-number: (string-ascii 32),
    active: bool,
    reputation-score: uint,
    total-notarizations: uint,
    registration-block: uint,
    specializations: (list 5 (string-ascii 32))
  }
)

;; Principal to Notary ID mapping
(define-map notary-addresses
  { address: principal }
  { notary-id: uint }
)

;; Document Records
(define-map documents
  { document-id: uint }
  {
    document-hash: (buff 32),
    document-type: (string-ascii 32),
    submitter: principal,
    notary-id: uint,
    status: (string-ascii 16),
    submission-block: uint,
    notarization-block: (optional uint),
    expiry-block: (optional uint),
    metadata: (string-ascii 256),
    fee-paid: uint,
    signatures: (list 3 (buff 65))
  }
)

;; Document Hash to ID mapping for verification
(define-map document-hashes
  { hash: (buff 32) }
  { document-id: uint }
)

;; Notary Earnings
(define-map notary-earnings
  { notary-id: uint }
  { total-earned: uint, available-balance: uint }
)

;; Document Status History
(define-map status-history
  { document-id: uint, sequence: uint }
  {
    status: (string-ascii 16),
    block-height: uint,
    updated-by: principal,
    notes: (string-ascii 128)
  }
)

;; Track next sequence number for each document
(define-map document-sequence-counters
  { document-id: uint }
  { next-sequence: uint }
)

;; Private Functions

;; Check if contract is paused
(define-private (check-contract-active)
  (if (var-get contract-paused)
    ERR_CONTRACT_PAUSED
    (ok true)
  )
)

;; Validate notary authorization
(define-private (is-authorized-notary (notary-address principal))
  (match (map-get? notary-addresses { address: notary-address })
    entry 
    (match (map-get? notaries { notary-id: (get notary-id entry) })
      notary-data (get active notary-data)
      false
    )
    false
  )
)

;; Calculate notarization fee
(define-private (calculate-total-fee (document-type (string-ascii 32)))
  (let 
    (
      (base-fee (var-get base-notarization-fee))
      (type-multiplier (if (is-eq document-type "complex-legal") u2 u1))
    )
    (* base-fee type-multiplier)
  )
)

;; Update notary reputation
(define-private (update-notary-reputation (notary-id uint) (rating uint))
  (match (map-get? notaries { notary-id: notary-id })
    notary-data
    (let
      (
        (current-score (get reputation-score notary-data))
        (total-notarizations (get total-notarizations notary-data))
        (new-score (/ (+ (* current-score total-notarizations) rating) (+ total-notarizations u1)))
      )
      (map-set notaries
        { notary-id: notary-id }
        (merge notary-data {
          reputation-score: new-score,
          total-notarizations: (+ total-notarizations u1)
        })
      )
      (ok new-score)
    )
    ERR_INVALID_NOTARY
  )
)

;; Record status change
(define-private (record-status-change (document-id uint) (status (string-ascii 16)) (notes (string-ascii 128)))
  (let
    (
      (current-counter (default-to { next-sequence: u1 } (map-get? document-sequence-counters { document-id: document-id })))
      (sequence (get next-sequence current-counter))
    )
    (map-set status-history
      { document-id: document-id, sequence: sequence }
      {
        status: status,
        block-height: block-height,
        updated-by: tx-sender,
        notes: notes
      }
    )
    (map-set document-sequence-counters
      { document-id: document-id }
      { next-sequence: (+ sequence u1) }
    )
  )
)

;; Public Functions

;; Register a new notary
(define-public (register-notary 
  (name (string-ascii 64))
  (license-number (string-ascii 32))
  (specializations (list 5 (string-ascii 32)))
)
  (let
    (
      (notary-id (var-get next-notary-id))
    )
    (try! (check-contract-active))
    (asserts! (is-none (map-get? notary-addresses { address: tx-sender })) ERR_ALREADY_EXISTS)
    
    (map-set notaries
      { notary-id: notary-id }
      {
        address: tx-sender,
        name: name,
        license-number: license-number,
        active: true,
        reputation-score: u100, ;; Starting reputation
        total-notarizations: u0,
        registration-block: block-height,
        specializations: specializations
      }
    )
    
    (map-set notary-addresses
      { address: tx-sender }
      { notary-id: notary-id }
    )
    
    (map-set notary-earnings
      { notary-id: notary-id }
      { total-earned: u0, available-balance: u0 }
    )
    
    (var-set next-notary-id (+ notary-id u1))
    (ok notary-id)
  )
)

;; Submit document for notarization
(define-public (submit-document
  (document-hash (buff 32))
  (document-type (string-ascii 32))
  (preferred-notary-id uint)
  (metadata (string-ascii 256))
  (expiry-blocks (optional uint))
)
  (let
    (
      (document-id (var-get next-document-id))
      (total-fee (calculate-total-fee document-type))
      (expiry-block (match expiry-blocks
        blocks (some (+ block-height blocks))
        none
      ))
    )
    (try! (check-contract-active))
    (asserts! (is-none (map-get? document-hashes { hash: document-hash })) ERR_ALREADY_EXISTS)
    (asserts! (>= (stx-get-balance tx-sender) total-fee) ERR_INSUFFICIENT_PAYMENT)
    
    ;; Validate preferred notary
    (asserts! (is-some (map-get? notaries { notary-id: preferred-notary-id })) ERR_INVALID_NOTARY)
    (let ((notary-data (unwrap! (map-get? notaries { notary-id: preferred-notary-id }) ERR_INVALID_NOTARY)))
      (asserts! (get active notary-data) ERR_INVALID_NOTARY)
    )
    
    ;; Transfer payment
    (try! (stx-transfer? total-fee tx-sender (as-contract tx-sender)))
    
    ;; Create document record
    (map-set documents
      { document-id: document-id }
      {
        document-hash: document-hash,
        document-type: document-type,
        submitter: tx-sender,
        notary-id: preferred-notary-id,
        status: "pending",
        submission-block: block-height,
        notarization-block: none,
        expiry-block: expiry-block,
        metadata: metadata,
        fee-paid: total-fee,
        signatures: (list)
      }
    )
    
    (map-set document-hashes
      { hash: document-hash }
      { document-id: document-id }
    )
    
    (record-status-change document-id "pending" "Document submitted for notarization")
    
    (var-set next-document-id (+ document-id u1))
    (ok document-id)
  )
)

;; Notarize document
(define-public (notarize-document
  (document-id uint)
  (notary-signature (buff 65))
  (compliance-notes (string-ascii 128))
)
  (let
    (
      (document-data (unwrap! (map-get? documents { document-id: document-id }) ERR_DOCUMENT_NOT_FOUND))
      (notary-id-data (unwrap! (map-get? notary-addresses { address: tx-sender }) ERR_UNAUTHORIZED))
      (notary-id (get notary-id notary-id-data))
    )
    (try! (check-contract-active))
    (asserts! (is-eq (get status document-data) "pending") ERR_INVALID_STATUS)
    (asserts! (is-eq (get notary-id document-data) notary-id) ERR_UNAUTHORIZED)
    (asserts! (is-authorized-notary tx-sender) ERR_INVALID_NOTARY)
    
    ;; Check if document hasn't expired
    (match (get expiry-block document-data)
      expiry (asserts! (<= block-height expiry) ERR_INVALID_STATUS)
      true
    )
    
    ;; Update document status
    (map-set documents
      { document-id: document-id }
      (merge document-data {
        status: "notarized",
        notarization-block: (some block-height),
        signatures: (unwrap! (as-max-len? (append (get signatures document-data) notary-signature) u3) ERR_INVALID_STATUS)
      })
    )
    
    ;; Calculate and distribute fees
    (let
      (
        (total-fee (get fee-paid document-data))
        (contract-fee (/ (* total-fee (var-get contract-fee-percentage)) u100))
        (notary-fee (- total-fee contract-fee))
        (current-earnings (default-to { total-earned: u0, available-balance: u0 } (map-get? notary-earnings { notary-id: notary-id })))
      )
      (map-set notary-earnings
        { notary-id: notary-id }
        {
          total-earned: (+ (get total-earned current-earnings) notary-fee),
          available-balance: (+ (get available-balance current-earnings) notary-fee)
        }
      )
    )
    
    (record-status-change document-id "notarized" compliance-notes)
    (try! (update-notary-reputation notary-id u100)) ;; Perfect rating for completed notarization
    
    (ok true)
  )
)

;; Verify document authenticity
(define-public (verify-document (document-hash (buff 32)))
  (match (map-get? document-hashes { hash: document-hash })
    hash-data
    (match (map-get? documents { document-id: (get document-id hash-data) })
      document-data
      (ok {
        document-id: (get document-id hash-data),
        status: (get status document-data),
        notarization-block: (get notarization-block document-data),
        notary-id: (get notary-id document-data),
        submitter: (get submitter document-data),
        document-type: (get document-type document-data)
      })
      ERR_DOCUMENT_NOT_FOUND
    )
    ERR_DOCUMENT_NOT_FOUND
  )
)

;; Notary withdrawal function
(define-public (withdraw-earnings)
  (let
    (
      (notary-data (unwrap! (map-get? notary-addresses { address: tx-sender }) ERR_UNAUTHORIZED))
      (notary-id (get notary-id notary-data))
      (earnings (unwrap! (map-get? notary-earnings { notary-id: notary-id }) ERR_NOT_FOUND))
      (available-balance (get available-balance earnings))
    )
    (asserts! (> available-balance u0) ERR_INSUFFICIENT_PAYMENT)
    (asserts! (is-authorized-notary tx-sender) ERR_INVALID_NOTARY)
    
    ;; Update earnings record
    (map-set notary-earnings
      { notary-id: notary-id }
      (merge earnings { available-balance: u0 })
    )
    
    ;; Transfer funds
    (try! (as-contract (stx-transfer? available-balance tx-sender tx-sender)))
    (ok available-balance)
  )
)

;; Update document status (for special cases)
(define-public (update-document-status
  (document-id uint)
  (new-status (string-ascii 16))
  (notes (string-ascii 128))
)
  (let
    (
      (document-data (unwrap! (map-get? documents { document-id: document-id }) ERR_DOCUMENT_NOT_FOUND))
    )
    (asserts! (or 
      (is-eq tx-sender (get submitter document-data))
      (is-eq tx-sender CONTRACT_OWNER)
    ) ERR_UNAUTHORIZED)
    
    (map-set documents
      { document-id: document-id }
      (merge document-data { status: new-status })
    )
    
    (record-status-change document-id new-status notes)
    (ok true)
  )
)

;; Admin Functions

;; Toggle contract pause
(define-public (toggle-contract-pause)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set contract-paused (not (var-get contract-paused)))
    (ok (var-get contract-paused))
  )
)

;; Update base notarization fee
(define-public (update-base-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set base-notarization-fee new-fee)
    (ok new-fee)
  )
)

;; Deactivate notary (admin only)
(define-public (deactivate-notary (notary-id uint))
  (let
    (
      (notary-data (unwrap! (map-get? notaries { notary-id: notary-id }) ERR_INVALID_NOTARY))
    )
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    
    (map-set notaries
      { notary-id: notary-id }
      (merge notary-data { active: false })
    )
    (ok true)
  )
)

;; Read-Only Functions

;; Get document details
(define-read-only (get-document-details (document-id uint))
  (map-get? documents { document-id: document-id })
)

;; Get notary details
(define-read-only (get-notary-details (notary-id uint))
  (map-get? notaries { notary-id: notary-id })
)

;; Get notary by address
(define-read-only (get-notary-by-address (address principal))
  (match (map-get? notary-addresses { address: address })
    entry (map-get? notaries { notary-id: (get notary-id entry) })
    none
  )
)

;; Get notary earnings
(define-read-only (get-notary-earnings (notary-id uint))
  (map-get? notary-earnings { notary-id: notary-id })
)

;; Get contract statistics
(define-read-only (get-contract-stats)
  (ok {
    total-documents: (- (var-get next-document-id) u1),
    total-notaries: (- (var-get next-notary-id) u1),
    base-fee: (var-get base-notarization-fee),
    contract-paused: (var-get contract-paused),
    contract-fee-percentage: (var-get contract-fee-percentage)
  })
)

;; Get document status history
(define-read-only (get-status-history (document-id uint) (sequence uint))
  (map-get? status-history { document-id: document-id, sequence: sequence })
)

;; Check if document exists by hash
(define-read-only (document-exists (document-hash (buff 32)))
  (is-some (map-get? document-hashes { hash: document-hash }))
)

;; Get current fees
(define-read-only (get-notarization-fee (document-type (string-ascii 32)))
  (ok (calculate-total-fee document-type))
)
