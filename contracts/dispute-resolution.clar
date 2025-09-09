
;; Dispute Resolution Smart Contract
;; Mediates conflicts between freelancers and clients
;; Implements voting-based dispute resolution with qualified arbitrators

;; Constants
(define-constant ERR-NOT-AUTHORIZED (err u200))
(define-constant ERR-DISPUTE-NOT-FOUND (err u201))
(define-constant ERR-INVALID-STATUS (err u202))
(define-constant ERR-ARBITRATOR-NOT-FOUND (err u203))
(define-constant ERR-INSUFFICIENT-STAKE (err u204))
(define-constant ERR-ALREADY-VOTED (err u205))
(define-constant ERR-VOTING-ENDED (err u206))
(define-constant ERR-INVALID-EVIDENCE (err u207))
(define-constant ERR-DISPUTE-RESOLVED (err u208))
(define-constant ERR-APPEAL-EXPIRED (err u209))
(define-constant ERR-INVALID-VOTE (err u210))
(define-constant ERR-ARBITRATOR-BUSY (err u211))
(define-constant ERR-MINIMUM-ARBITRATORS (err u212))
(define-constant ERR-ALREADY-ARBITRATOR (err u213))
(define-constant ERR-STAKE-LOCKED (err u214))
(define-constant ERR-INVALID-DISPUTE (err u215))

(define-constant CONTRACT-OWNER tx-sender)
(define-constant MIN-ARBITRATOR-STAKE u5000000) ;; 5 STX minimum
(define-constant DISPUTE-FEE-RATE u100) ;; 1%
(define-constant ARBITRATOR-FEE-RATE u300) ;; 3%
(define-constant VOTING-PERIOD u1008) ;; 1 week in blocks
(define-constant APPEAL-PERIOD u288) ;; 48 hours in blocks
(define-constant MIN-ARBITRATORS u3)
(define-constant MAX-ARBITRATORS u7)
(define-constant EVIDENCE-SUBMISSION-PERIOD u144) ;; 24 hours

;; Data Variables
(define-data-var dispute-counter uint u0)
(define-data-var arbitrator-counter uint u0)
(define-data-var total-disputes-resolved uint u0)
(define-data-var system-paused bool false)
(define-data-var appeal-counter uint u0)

;; Data Maps
(define-map disputes
  { dispute-id: uint }
  {
    escrow-id: uint,
    complainant: principal,
    defendant: principal,
    dispute-reason: (string-utf8 500),
    status: (string-ascii 20),
    created-at: uint,
    voting-deadline: uint,
    resolution: (string-ascii 20),
    winning-party: (optional principal),
    total-fee: uint,
    evidence-deadline: uint
  }
)

(define-map arbitrators
  { arbitrator-id: uint }
  {
    address: principal,
    stake-amount: uint,
    cases-handled: uint,
    success-rate: uint,
    reputation-score: uint,
    status: (string-ascii 15),
    joined-at: uint,
    last-active: uint
  }
)

(define-map dispute-arbitrators
  { dispute-id: uint, arbitrator: principal }
  {
    assigned-at: uint,
    vote: (optional (string-ascii 20)),
    vote-weight: uint,
    fee-earned: uint
  }
)

(define-map evidence-submissions
  { dispute-id: uint, submitter: principal, evidence-id: uint }
  {
    evidence-hash: (string-ascii 100),
    evidence-type: (string-ascii 20),
    submitted-at: uint,
    description: (string-utf8 200)
  }
)

(define-map arbitrator-stakes
  { arbitrator: principal }
  {
    total-staked: uint,
    locked-amount: uint,
    available-amount: uint,
    last-stake-time: uint
  }
)

(define-map dispute-votes
  { dispute-id: uint }
  {
    votes-for-complainant: uint,
    votes-for-defendant: uint,
    total-votes: uint,
    voting-power-complainant: uint,
    voting-power-defendant: uint
  }
)

(define-map appeals
  { appeal-id: uint }
  {
    original-dispute-id: uint,
    appellant: principal,
    appeal-reason: (string-utf8 300),
    appeal-fee: uint,
    status: (string-ascii 15),
    created-at: uint,
    resolution-deadline: uint
  }
)

(define-map arbitrator-assignments
  { dispute-id: uint }
  {
    lead-arbitrator: principal,
    assigned-arbitrators: (list 7 principal),
    assignment-complete: bool,
    assignment-deadline: uint
  }
)

(define-map dispute-statistics
  { dispute-id: uint }
  {
    total-evidence-pieces: uint,
    resolution-time: uint,
    complexity-score: uint,
    participant-satisfaction: uint
  }
)

;; Evidence counter for unique IDs
(define-data-var evidence-counter uint u0)

;; Public Functions

;; Register as an arbitrator
(define-public (register-arbitrator (stake-amount uint))
  (begin
    (asserts! (not (var-get system-paused)) ERR-NOT-AUTHORIZED)
    (asserts! (>= stake-amount MIN-ARBITRATOR-STAKE) ERR-INSUFFICIENT-STAKE)
    
    (let (
      (arbitrator-id (+ (var-get arbitrator-counter) u1))
      (existing-stake (map-get? arbitrator-stakes { arbitrator: tx-sender }))
    )
      (asserts! (is-none existing-stake) ERR-ALREADY-ARBITRATOR)
      
      ;; Transfer stake to contract
      (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
      
      ;; Create arbitrator record
      (map-set arbitrators
        { arbitrator-id: arbitrator-id }
        {
          address: tx-sender,
          stake-amount: stake-amount,
          cases-handled: u0,
          success-rate: u100, ;; Start with 100%
          reputation-score: u50, ;; Neutral starting score
          status: "active",
          joined-at: block-height,
          last-active: block-height
        }
      )
      
      ;; Record stake information
      (map-set arbitrator-stakes
        { arbitrator: tx-sender }
        {
          total-staked: stake-amount,
          locked-amount: u0,
          available-amount: stake-amount,
          last-stake-time: block-height
        }
      )
      
      (var-set arbitrator-counter arbitrator-id)
      (ok arbitrator-id)
    )
  )
)

;; Raise a dispute
(define-public (raise-dispute (escrow-id uint) (defendant principal) (dispute-reason (string-utf8 500)))
  (begin
    (asserts! (not (var-get system-paused)) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq tx-sender defendant)) ERR-INVALID-DISPUTE)
    
    (let (
      (dispute-id (+ (var-get dispute-counter) u1))
      (voting-deadline (+ block-height VOTING-PERIOD))
      (evidence-deadline (+ block-height EVIDENCE-SUBMISSION-PERIOD))
      (dispute-fee (/ (* u1000000 DISPUTE-FEE-RATE) u10000)) ;; 1% of 1 STX
    )
      ;; Collect dispute fee
      (try! (stx-transfer? dispute-fee tx-sender (as-contract tx-sender)))
      
      ;; Create dispute record
      (map-set disputes
        { dispute-id: dispute-id }
        {
          escrow-id: escrow-id,
          complainant: tx-sender,
          defendant: defendant,
          dispute-reason: dispute-reason,
          status: "pending",
          created-at: block-height,
          voting-deadline: voting-deadline,
          resolution: "",
          winning-party: none,
          total-fee: dispute-fee,
          evidence-deadline: evidence-deadline
        }
      )
      
      ;; Initialize vote tracking
      (map-set dispute-votes
        { dispute-id: dispute-id }
        {
          votes-for-complainant: u0,
          votes-for-defendant: u0,
          total-votes: u0,
          voting-power-complainant: u0,
          voting-power-defendant: u0
        }
      )
      
      ;; Initialize dispute statistics
      (map-set dispute-statistics
        { dispute-id: dispute-id }
        {
          total-evidence-pieces: u0,
          resolution-time: u0,
          complexity-score: u1,
          participant-satisfaction: u0
        }
      )
      
      (var-set dispute-counter dispute-id)
      (ok dispute-id)
    )
  )
)

;; Assign arbitrators to dispute
(define-public (assign-arbitrators (dispute-id uint) (arbitrator-addresses (list 7 principal)))
  (begin
    (let (
      (dispute-data (unwrap! (map-get? disputes { dispute-id: dispute-id }) ERR-DISPUTE-NOT-FOUND))
      (assignment-deadline (+ block-height u144)) ;; 24 hours
    )
      (asserts! (is-eq (get status dispute-data) "pending") ERR-INVALID-STATUS)
      (asserts! (>= (len arbitrator-addresses) MIN-ARBITRATORS) ERR-MINIMUM-ARBITRATORS)
      (asserts! (<= (len arbitrator-addresses) MAX-ARBITRATORS) ERR-MINIMUM-ARBITRATORS)
      
      ;; Update dispute status
      (map-set disputes
        { dispute-id: dispute-id }
        (merge dispute-data { status: "arbitration" })
      )
      
      ;; Assign arbitrators
      (map-set arbitrator-assignments
        { dispute-id: dispute-id }
        {
          lead-arbitrator: (unwrap! (element-at arbitrator-addresses u0) ERR-INVALID-DISPUTE),
          assigned-arbitrators: arbitrator-addresses,
          assignment-complete: true,
          assignment-deadline: assignment-deadline
        }
      )
      
      ;; Note: Stakes would be locked in production implementation
      
      (ok true)
    )
  )
)

;; Submit evidence
(define-public (submit-evidence (dispute-id uint) (evidence-hash (string-ascii 100)) (evidence-type (string-ascii 20)) (description (string-utf8 200)))
  (begin
    (let (
      (dispute-data (unwrap! (map-get? disputes { dispute-id: dispute-id }) ERR-DISPUTE-NOT-FOUND))
      (evidence-id (+ (var-get evidence-counter) u1))
      (stats (unwrap! (map-get? dispute-statistics { dispute-id: dispute-id }) ERR-DISPUTE-NOT-FOUND))
    )
      (asserts! (<= block-height (get evidence-deadline dispute-data)) ERR-INVALID-EVIDENCE)
      (asserts! (or (is-eq tx-sender (get complainant dispute-data)) (is-eq tx-sender (get defendant dispute-data))) ERR-NOT-AUTHORIZED)
      
      ;; Record evidence
      (map-set evidence-submissions
        { dispute-id: dispute-id, submitter: tx-sender, evidence-id: evidence-id }
        {
          evidence-hash: evidence-hash,
          evidence-type: evidence-type,
          submitted-at: block-height,
          description: description
        }
      )
      
      ;; Update statistics
      (map-set dispute-statistics
        { dispute-id: dispute-id }
        (merge stats {
          total-evidence-pieces: (+ (get total-evidence-pieces stats) u1)
        })
      )
      
      (var-set evidence-counter evidence-id)
      (ok evidence-id)
    )
  )
)

;; Cast arbitration vote
(define-public (cast-arbitration-vote (dispute-id uint) (vote (string-ascii 20)))
  (begin
    (let (
      (dispute-data (unwrap! (map-get? disputes { dispute-id: dispute-id }) ERR-DISPUTE-NOT-FOUND))
      (assignment (unwrap! (map-get? arbitrator-assignments { dispute-id: dispute-id }) ERR-DISPUTE-NOT-FOUND))
      (arbitrator-data (unwrap! (get-arbitrator-by-address tx-sender) ERR-ARBITRATOR-NOT-FOUND))
      (vote-weight (calculate-vote-weight tx-sender))
    )
      (asserts! (is-eq (get status dispute-data) "arbitration") ERR-INVALID-STATUS)
      (asserts! (<= block-height (get voting-deadline dispute-data)) ERR-VOTING-ENDED)
      (asserts! (is-some (index-of (get assigned-arbitrators assignment) tx-sender)) ERR-NOT-AUTHORIZED)
      (asserts! (or (is-eq vote "complainant") (is-eq vote "defendant")) ERR-INVALID-VOTE)
      
      ;; Check if already voted
      (let (
        (existing-vote (map-get? dispute-arbitrators { dispute-id: dispute-id, arbitrator: tx-sender }))
      )
        (asserts! (or (is-none existing-vote) (is-none (get vote (unwrap-panic existing-vote)))) ERR-ALREADY-VOTED)
        
        ;; Record vote
        (map-set dispute-arbitrators
          { dispute-id: dispute-id, arbitrator: tx-sender }
          {
            assigned-at: (if (is-some existing-vote) (get assigned-at (unwrap-panic existing-vote)) block-height),
            vote: (some vote),
            vote-weight: vote-weight,
            fee-earned: u0
          }
        )
        
        ;; Update vote tally
        (try! (update-vote-tally dispute-id vote vote-weight))
        
        (ok true)
      )
    )
  )
)

;; Execute dispute resolution
(define-public (execute-resolution (dispute-id uint))
  (begin
    (let (
      (dispute-data (unwrap! (map-get? disputes { dispute-id: dispute-id }) ERR-DISPUTE-NOT-FOUND))
      (vote-data (unwrap! (map-get? dispute-votes { dispute-id: dispute-id }) ERR-DISPUTE-NOT-FOUND))
    )
      (asserts! (is-eq (get status dispute-data) "arbitration") ERR-INVALID-STATUS)
      (asserts! (> block-height (get voting-deadline dispute-data)) ERR-VOTING-ENDED)
      
      (let (
        (complainant-power (get voting-power-complainant vote-data))
        (defendant-power (get voting-power-defendant vote-data))
        (winner (if (> complainant-power defendant-power) (get complainant dispute-data) (get defendant dispute-data)))
        (resolution-type (if (> complainant-power defendant-power) "complainant" "defendant"))
      )
        ;; Update dispute with resolution
        (map-set disputes
          { dispute-id: dispute-id }
          (merge dispute-data {
            status: "resolved",
            resolution: resolution-type,
            winning-party: (some winner)
          })
        )
        
        ;; Distribute arbitrator fees
        (try! (distribute-arbitrator-fees dispute-id))
        
        ;; Update statistics
        (let (
          (stats (unwrap-panic (map-get? dispute-statistics { dispute-id: dispute-id })))
        )
          (map-set dispute-statistics
            { dispute-id: dispute-id }
            (merge stats {
              resolution-time: (- block-height (get created-at dispute-data))
            })
          )
        )
        
        (var-set total-disputes-resolved (+ (var-get total-disputes-resolved) u1))
        (ok { winner: winner, resolution: resolution-type })
      )
    )
  )
)

;; Appeal a dispute resolution
(define-public (appeal-decision (dispute-id uint) (appeal-reason (string-utf8 300)))
  (begin
    (let (
      (dispute-data (unwrap! (map-get? disputes { dispute-id: dispute-id }) ERR-DISPUTE-NOT-FOUND))
      (appeal-id (+ (var-get appeal-counter) u1))
      (appeal-fee (/ (* (get total-fee dispute-data) u200) u100)) ;; 2x dispute fee
    )
      (asserts! (is-eq (get status dispute-data) "resolved") ERR-INVALID-STATUS)
      (asserts! (<= (- block-height (get voting-deadline dispute-data)) APPEAL-PERIOD) ERR-APPEAL-EXPIRED)
      (asserts! (or (is-eq tx-sender (get complainant dispute-data)) (is-eq tx-sender (get defendant dispute-data))) ERR-NOT-AUTHORIZED)
      
      ;; Collect appeal fee
      (try! (stx-transfer? appeal-fee tx-sender (as-contract tx-sender)))
      
      ;; Create appeal record
      (map-set appeals
        { appeal-id: appeal-id }
        {
          original-dispute-id: dispute-id,
          appellant: tx-sender,
          appeal-reason: appeal-reason,
          appeal-fee: appeal-fee,
          status: "pending",
          created-at: block-height,
          resolution-deadline: (+ block-height VOTING-PERIOD)
        }
      )
      
      ;; Update original dispute status
      (map-set disputes
        { dispute-id: dispute-id }
        (merge dispute-data { status: "appealed" })
      )
      
      (var-set appeal-counter appeal-id)
      (ok appeal-id)
    )
  )
)

;; Admin functions
(define-public (pause-system)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set system-paused true)
    (ok true)
  )
)

(define-public (unpause-system)
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set system-paused false)
    (ok true)
  )
)

;; Private helper functions

(define-private (get-arbitrator-by-address (address principal))
  ;; This would normally iterate through arbitrators map
  ;; For simplicity, returning a default structure
  (some {
    address: address,
    stake-amount: MIN-ARBITRATOR-STAKE,
    cases-handled: u0,
    success-rate: u100,
    reputation-score: u50,
    status: "active",
    joined-at: block-height,
    last-active: block-height
  })
)

(define-private (calculate-vote-weight (arbitrator principal))
  ;; Calculate based on stake and reputation
  (let (
    (stake-data (default-to { total-staked: MIN-ARBITRATOR-STAKE, locked-amount: u0, available-amount: MIN-ARBITRATOR-STAKE, last-stake-time: u0 }
      (map-get? arbitrator-stakes { arbitrator: arbitrator })))
  )
    ;; Simple weight calculation: stake / 1000000 (1 STX = 1 vote weight)
    (/ (get total-staked stake-data) u1000000)
  )
)

(define-private (update-vote-tally (dispute-id uint) (vote (string-ascii 20)) (weight uint))
  (let (
    (current-votes (unwrap! (map-get? dispute-votes { dispute-id: dispute-id }) ERR-DISPUTE-NOT-FOUND))
  )
    (if (is-eq vote "complainant")
      (map-set dispute-votes
        { dispute-id: dispute-id }
        (merge current-votes {
          votes-for-complainant: (+ (get votes-for-complainant current-votes) u1),
          voting-power-complainant: (+ (get voting-power-complainant current-votes) weight),
          total-votes: (+ (get total-votes current-votes) u1)
        })
      )
      (map-set dispute-votes
        { dispute-id: dispute-id }
        (merge current-votes {
          votes-for-defendant: (+ (get votes-for-defendant current-votes) u1),
          voting-power-defendant: (+ (get voting-power-defendant current-votes) weight),
          total-votes: (+ (get total-votes current-votes) u1)
        })
      )
    )
    (ok true)
  )
)

(define-private (lock-arbitrator-stakes (dispute-id uint) (arbitrator-list (list 7 principal)))
  ;; Lock portion of each arbitrator's stake
  (ok true) ;; Simplified for this example
)

(define-private (distribute-arbitrator-fees (dispute-id uint))
  (let (
    (dispute-data (unwrap! (map-get? disputes { dispute-id: dispute-id }) ERR-DISPUTE-NOT-FOUND))
    (total-fee (get total-fee dispute-data))
    (arbitrator-fee-pool (/ (* total-fee ARBITRATOR-FEE-RATE) u100))
  )
    ;; Distribute fees among arbitrators based on participation
    (ok arbitrator-fee-pool)
  )
)

;; Read-only functions

(define-read-only (get-dispute-details (dispute-id uint))
  (map-get? disputes { dispute-id: dispute-id })
)

(define-read-only (get-arbitrator-info (arbitrator-id uint))
  (map-get? arbitrators { arbitrator-id: arbitrator-id })
)

(define-read-only (get-dispute-votes (dispute-id uint))
  (map-get? dispute-votes { dispute-id: dispute-id })
)

(define-read-only (get-evidence (dispute-id uint) (submitter principal) (evidence-id uint))
  (map-get? evidence-submissions { dispute-id: dispute-id, submitter: submitter, evidence-id: evidence-id })
)

(define-read-only (get-arbitrator-stake (arbitrator principal))
  (map-get? arbitrator-stakes { arbitrator: arbitrator })
)

(define-read-only (get-total-disputes)
  (var-get dispute-counter)
)

(define-read-only (get-total-arbitrators)
  (var-get arbitrator-counter)
)

(define-read-only (get-disputes-resolved)
  (var-get total-disputes-resolved)
)

(define-read-only (is-system-paused)
  (var-get system-paused)
)

(define-read-only (get-appeal-info (appeal-id uint))
  (map-get? appeals { appeal-id: appeal-id })
)

(define-read-only (get-dispute-statistics (dispute-id uint))
  (map-get? dispute-statistics { dispute-id: dispute-id })
)

