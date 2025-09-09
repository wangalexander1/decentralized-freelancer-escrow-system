
;; Main Escrow Smart Contract
;; Facilitates secure transactions between freelancers and clients
;; Supports milestone-based payments and automated fund release

;; Constants
(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-ESCROW-NOT-FOUND (err u101))
(define-constant ERR-INVALID-STATUS (err u102))
(define-constant ERR-INSUFFICIENT-BALANCE (err u103))
(define-constant ERR-DEADLINE-PASSED (err u104))
(define-constant ERR-MILESTONE-NOT-FOUND (err u105))
(define-constant ERR-ALREADY-APPROVED (err u106))
(define-constant ERR-INVALID-AMOUNT (err u107))
(define-constant ERR-ESCROW-EXPIRED (err u108))
(define-constant ERR-UNAUTHORIZED-PARTY (err u109))
(define-constant ERR-FUNDS-ALREADY-RELEASED (err u110))
(define-constant ERR-ESCROW-CANCELLED (err u111))
(define-constant ERR-MILESTONE-INCOMPLETE (err u112))
(define-constant ERR-INVALID-MILESTONE (err u113))
(define-constant ERR-ESCROW-FUNDED (err u114))

(define-constant CONTRACT-OWNER tx-sender)
(define-constant PLATFORM-FEE-RATE u250) ;; 2.5%
(define-constant FEE-DENOMINATOR u10000)
(define-constant AUTO-RELEASE-PERIOD u10080) ;; 1 week in blocks
(define-constant MAX-MILESTONES u20)
(define-constant MIN-ESCROW-AMOUNT u100000) ;; 0.1 STX minimum

;; Data Variables
(define-data-var escrow-counter uint u0)
(define-data-var milestone-counter uint u0)
(define-data-var total-fees-collected uint u0)
(define-data-var platform-paused bool false)

;; Data Maps
(define-map escrows
  { escrow-id: uint }
  {
    client: principal,
    freelancer: principal,
    total-amount: uint,
    released-amount: uint,
    status: (string-ascii 20),
    deadline: uint,
    created-at: uint,
    description: (string-utf8 500),
    completion-confirmed: bool,
    auto-release-height: uint
  }
)

(define-map milestones
  { escrow-id: uint, milestone-id: uint }
  {
    amount: uint,
    description: (string-utf8 200),
    status: (string-ascii 15),
    deliverable-hash: (string-ascii 100),
    submitted-at: uint,
    approved-at: uint,
    auto-approve-height: uint
  }
)

(define-map escrow-participants
  { escrow-id: uint, participant: principal }
  {
    role: (string-ascii 15),
    joined-at: uint,
    reputation-score: uint
  }
)

(define-map user-stats
  { user: principal }
  {
    total-escrows: uint,
    completed-escrows: uint,
    total-volume: uint,
    average-rating: uint,
    dispute-count: uint
  }
)

(define-map escrow-extensions
  { escrow-id: uint }
  {
    extended-deadline: uint,
    extension-reason: (string-utf8 200),
    requested-by: principal,
    approved-by: principal
  }
)

(define-map platform-fees
  { escrow-id: uint }
  {
    total-fee: uint,
    collected: bool,
    collection-height: uint
  }
)

;; Public Functions

;; Create new escrow agreement
(define-public (create-escrow (freelancer principal) (total-amount uint) (deadline uint) (description (string-utf8 500)))
  (begin
    (asserts! (not (var-get platform-paused)) ERR-NOT-AUTHORIZED)
    (asserts! (> total-amount MIN-ESCROW-AMOUNT) ERR-INVALID-AMOUNT)
    (asserts! (> deadline block-height) ERR-DEADLINE-PASSED)
    (asserts! (not (is-eq tx-sender freelancer)) ERR-UNAUTHORIZED-PARTY)
    
    (let (
      (escrow-id (+ (var-get escrow-counter) u1))
      (platform-fee (/ (* total-amount PLATFORM-FEE-RATE) FEE-DENOMINATOR))
      (auto-release-height (+ deadline AUTO-RELEASE-PERIOD))
    )
      ;; Create escrow record
      (map-set escrows
        { escrow-id: escrow-id }
        {
          client: tx-sender,
          freelancer: freelancer,
          total-amount: total-amount,
          released-amount: u0,
          status: "created",
          deadline: deadline,
          created-at: block-height,
          description: description,
          completion-confirmed: false,
          auto-release-height: auto-release-height
        }
      )
      
      ;; Set participant roles
      (map-set escrow-participants
        { escrow-id: escrow-id, participant: tx-sender }
        { role: "client", joined-at: block-height, reputation-score: u0 }
      )
      
      (map-set escrow-participants
        { escrow-id: escrow-id, participant: freelancer }
        { role: "freelancer", joined-at: block-height, reputation-score: u0 }
      )
      
      ;; Set platform fee
      (map-set platform-fees
        { escrow-id: escrow-id }
        { total-fee: platform-fee, collected: false, collection-height: u0 }
      )
      
      (var-set escrow-counter escrow-id)
      (ok escrow-id)
    )
  )
)

;; Fund escrow with STX tokens
(define-public (fund-escrow (escrow-id uint))
  (begin
    (let (
      (escrow-data (unwrap! (map-get? escrows { escrow-id: escrow-id }) ERR-ESCROW-NOT-FOUND))
      (required-amount (get total-amount escrow-data))
    )
      (asserts! (is-eq (get status escrow-data) "created") ERR-INVALID-STATUS)
      (asserts! (is-eq tx-sender (get client escrow-data)) ERR-NOT-AUTHORIZED)
      (asserts! (> block-height (get deadline escrow-data)) ERR-ESCROW-EXPIRED)
      
      ;; Transfer STX to contract
      (try! (stx-transfer? required-amount tx-sender (as-contract tx-sender)))
      
      ;; Update escrow status
      (map-set escrows
        { escrow-id: escrow-id }
        (merge escrow-data { status: "funded" })
      )
      
      (ok true)
    )
  )
)

;; Add milestone to escrow
(define-public (add-milestone (escrow-id uint) (amount uint) (description (string-utf8 200)))
  (begin
    (let (
      (escrow-data (unwrap! (map-get? escrows { escrow-id: escrow-id }) ERR-ESCROW-NOT-FOUND))
      (milestone-id (+ (var-get milestone-counter) u1))
      (auto-approve-height (+ block-height (* AUTO-RELEASE-PERIOD u2)))
    )
      (asserts! (is-eq tx-sender (get client escrow-data)) ERR-NOT-AUTHORIZED)
      (asserts! (is-eq (get status escrow-data) "funded") ERR-INVALID-STATUS)
      (asserts! (> amount u0) ERR-INVALID-AMOUNT)
      
      ;; Create milestone
      (map-set milestones
        { escrow-id: escrow-id, milestone-id: milestone-id }
        {
          amount: amount,
          description: description,
          status: "pending",
          deliverable-hash: "",
          submitted-at: u0,
          approved-at: u0,
          auto-approve-height: auto-approve-height
        }
      )
      
      (var-set milestone-counter milestone-id)
      (ok milestone-id)
    )
  )
)

;; Submit deliverable for milestone
(define-public (submit-deliverable (escrow-id uint) (milestone-id uint) (deliverable-hash (string-ascii 100)))
  (begin
    (let (
      (escrow-data (unwrap! (map-get? escrows { escrow-id: escrow-id }) ERR-ESCROW-NOT-FOUND))
      (milestone-data (unwrap! (map-get? milestones { escrow-id: escrow-id, milestone-id: milestone-id }) ERR-MILESTONE-NOT-FOUND))
    )
      (asserts! (is-eq tx-sender (get freelancer escrow-data)) ERR-NOT-AUTHORIZED)
      (asserts! (is-eq (get status milestone-data) "pending") ERR-INVALID-STATUS)
      
      ;; Update milestone with deliverable
      (map-set milestones
        { escrow-id: escrow-id, milestone-id: milestone-id }
        (merge milestone-data {
          status: "submitted",
          deliverable-hash: deliverable-hash,
          submitted-at: block-height
        })
      )
      
      (ok true)
    )
  )
)

;; Approve milestone completion
(define-public (approve-milestone (escrow-id uint) (milestone-id uint))
  (begin
    (let (
      (escrow-data (unwrap! (map-get? escrows { escrow-id: escrow-id }) ERR-ESCROW-NOT-FOUND))
      (milestone-data (unwrap! (map-get? milestones { escrow-id: escrow-id, milestone-id: milestone-id }) ERR-MILESTONE-NOT-FOUND))
    )
      (asserts! (is-eq tx-sender (get client escrow-data)) ERR-NOT-AUTHORIZED)
      (asserts! (is-eq (get status milestone-data) "submitted") ERR-INVALID-STATUS)
      
      ;; Update milestone status
      (map-set milestones
        { escrow-id: escrow-id, milestone-id: milestone-id }
        (merge milestone-data {
          status: "approved",
          approved-at: block-height
        })
      )
      
      (ok true)
    )
  )
)

;; Release funds for approved milestone
(define-public (release-milestone-funds (escrow-id uint) (milestone-id uint))
  (begin
    (let (
      (escrow-data (unwrap! (map-get? escrows { escrow-id: escrow-id }) ERR-ESCROW-NOT-FOUND))
      (milestone-data (unwrap! (map-get? milestones { escrow-id: escrow-id, milestone-id: milestone-id }) ERR-MILESTONE-NOT-FOUND))
      (release-amount (get amount milestone-data))
      (freelancer (get freelancer escrow-data))
    )
      (asserts! (is-eq (get status milestone-data) "approved") ERR-MILESTONE-INCOMPLETE)
      (asserts! (or (is-eq tx-sender (get client escrow-data)) (is-eq tx-sender freelancer)) ERR-NOT-AUTHORIZED)
      
      ;; Transfer funds to freelancer
      (try! (as-contract (stx-transfer? release-amount tx-sender freelancer)))
      
      ;; Update released amount in escrow
      (map-set escrows
        { escrow-id: escrow-id }
        (merge escrow-data {
          released-amount: (+ (get released-amount escrow-data) release-amount)
        })
      )
      
      ;; Update milestone status
      (map-set milestones
        { escrow-id: escrow-id, milestone-id: milestone-id }
        (merge milestone-data { status: "completed" })
      )
      
      (ok release-amount)
    )
  )
)

;; Complete entire escrow
(define-public (complete-escrow (escrow-id uint))
  (begin
    (let (
      (escrow-data (unwrap! (map-get? escrows { escrow-id: escrow-id }) ERR-ESCROW-NOT-FOUND))
      (remaining-amount (- (get total-amount escrow-data) (get released-amount escrow-data)))
      (freelancer (get freelancer escrow-data))
    )
      (asserts! (is-eq tx-sender (get client escrow-data)) ERR-NOT-AUTHORIZED)
      (asserts! (not (is-eq (get status escrow-data) "completed")) ERR-INVALID-STATUS)
      
      ;; Release any remaining funds
      (if (> remaining-amount u0)
        (try! (as-contract (stx-transfer? remaining-amount tx-sender freelancer)))
        true
      )
      
      ;; Update escrow status
      (map-set escrows
        { escrow-id: escrow-id }
        (merge escrow-data {
          status: "completed",
          completion-confirmed: true,
          released-amount: (get total-amount escrow-data)
        })
      )
      
      ;; Update user statistics
      (try! (update-user-completion-stats (get client escrow-data) escrow-id))
      (try! (update-user-completion-stats freelancer escrow-id))
      
      (ok remaining-amount)
    )
  )
)

;; Cancel escrow with mutual agreement
(define-public (cancel-escrow (escrow-id uint) (refund-percentage uint))
  (begin
    (let (
      (escrow-data (unwrap! (map-get? escrows { escrow-id: escrow-id }) ERR-ESCROW-NOT-FOUND))
      (total-amount (get total-amount escrow-data))
      (client (get client escrow-data))
      (freelancer (get freelancer escrow-data))
      (client-refund (/ (* total-amount refund-percentage) u100))
      (freelancer-payment (- total-amount client-refund))
    )
      (asserts! (or (is-eq tx-sender client) (is-eq tx-sender freelancer)) ERR-NOT-AUTHORIZED)
      (asserts! (<= refund-percentage u100) ERR-INVALID-AMOUNT)
      (asserts! (not (is-eq (get status escrow-data) "completed")) ERR-INVALID-STATUS)
      
      ;; Refund client
      (if (> client-refund u0)
        (try! (as-contract (stx-transfer? client-refund tx-sender client)))
        true
      )
      
      ;; Pay freelancer
      (if (> freelancer-payment u0)
        (try! (as-contract (stx-transfer? freelancer-payment tx-sender freelancer)))
        true
      )
      
      ;; Update escrow status
      (map-set escrows
        { escrow-id: escrow-id }
        (merge escrow-data { status: "cancelled" })
      )
      
      (ok { client-refund: client-refund, freelancer-payment: freelancer-payment })
    )
  )
)

;; Extend escrow deadline
(define-public (extend-deadline (escrow-id uint) (new-deadline uint) (reason (string-utf8 200)))
  (begin
    (let (
      (escrow-data (unwrap! (map-get? escrows { escrow-id: escrow-id }) ERR-ESCROW-NOT-FOUND))
    )
      (asserts! (or (is-eq tx-sender (get client escrow-data)) (is-eq tx-sender (get freelancer escrow-data))) ERR-NOT-AUTHORIZED)
      (asserts! (> new-deadline (get deadline escrow-data)) ERR-DEADLINE-PASSED)
      
      ;; Record extension
      (map-set escrow-extensions
        { escrow-id: escrow-id }
        {
          extended-deadline: new-deadline,
          extension-reason: reason,
          requested-by: tx-sender,
          approved-by: tx-sender
        }
      )
      
      ;; Update escrow deadline
      (map-set escrows
        { escrow-id: escrow-id }
        (merge escrow-data {
          deadline: new-deadline,
          auto-release-height: (+ new-deadline AUTO-RELEASE-PERIOD)
        })
      )
      
      (ok true)
    )
  )
)

;; Admin function to pause platform
(define-public (pause-platform)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set platform-paused true)
    (ok true)
  )
)

;; Admin function to unpause platform
(define-public (unpause-platform)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set platform-paused false)
    (ok true)
  )
)

;; Collect platform fees
(define-public (collect-platform-fees (escrow-id uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (let (
      (fee-data (unwrap! (map-get? platform-fees { escrow-id: escrow-id }) ERR-ESCROW-NOT-FOUND))
      (fee-amount (get total-fee fee-data))
    )
      (asserts! (not (get collected fee-data)) ERR-FUNDS-ALREADY-RELEASED)
      
      ;; Transfer fee to contract owner
      (try! (as-contract (stx-transfer? fee-amount tx-sender CONTRACT-OWNER)))
      
      ;; Mark fee as collected
      (map-set platform-fees
        { escrow-id: escrow-id }
        (merge fee-data {
          collected: true,
          collection-height: block-height
        })
      )
      
      (var-set total-fees-collected (+ (var-get total-fees-collected) fee-amount))
      (ok fee-amount)
    )
  )
)

;; Private function to update user completion statistics
(define-private (update-user-completion-stats (user principal) (escrow-id uint))
  (let (
    (current-stats (default-to
      { total-escrows: u0, completed-escrows: u0, total-volume: u0, average-rating: u0, dispute-count: u0 }
      (map-get? user-stats { user: user })
    ))
    (escrow-data (unwrap! (map-get? escrows { escrow-id: escrow-id }) ERR-ESCROW-NOT-FOUND))
  )
    (map-set user-stats
      { user: user }
      {
        total-escrows: (+ (get total-escrows current-stats) u1),
        completed-escrows: (+ (get completed-escrows current-stats) u1),
        total-volume: (+ (get total-volume current-stats) (get total-amount escrow-data)),
        average-rating: (get average-rating current-stats),
        dispute-count: (get dispute-count current-stats)
      }
    )
    (ok true)
  )
)

;; Read-only functions

;; Get escrow details
(define-read-only (get-escrow-details (escrow-id uint))
  (map-get? escrows { escrow-id: escrow-id })
)

;; Get milestone details
(define-read-only (get-milestone-details (escrow-id uint) (milestone-id uint))
  (map-get? milestones { escrow-id: escrow-id, milestone-id: milestone-id })
)

;; Get participant information
(define-read-only (get-participant-info (escrow-id uint) (participant principal))
  (map-get? escrow-participants { escrow-id: escrow-id, participant: participant })
)

;; Get user statistics
(define-read-only (get-user-stats (user principal))
  (map-get? user-stats { user: user })
)

;; Get total escrows created
(define-read-only (get-total-escrows)
  (var-get escrow-counter)
)

;; Get total milestones created
(define-read-only (get-total-milestones)
  (var-get milestone-counter)
)

;; Get total platform fees collected
(define-read-only (get-total-fees-collected)
  (var-get total-fees-collected)
)

;; Check if platform is paused
(define-read-only (is-platform-paused)
  (var-get platform-paused)
)

;; Get escrow extension details
(define-read-only (get-escrow-extension (escrow-id uint))
  (map-get? escrow-extensions { escrow-id: escrow-id })
)

;; Get platform fee details
(define-read-only (get-platform-fee-info (escrow-id uint))
  (map-get? platform-fees { escrow-id: escrow-id })
)

;; Check if escrow is eligible for auto-release
(define-read-only (is-eligible-for-auto-release (escrow-id uint))
  (let (
    (escrow-data (unwrap! (map-get? escrows { escrow-id: escrow-id }) (err false)))
  )
    (ok (>= block-height (get auto-release-height escrow-data)))
  )
)

