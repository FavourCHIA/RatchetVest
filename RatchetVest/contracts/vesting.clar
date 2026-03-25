;; RatchetVest: STX Vesting Schedule Registry
;; Cliff + linear vesting, pull-model withdrawals, pre-cliff revocation


(define-constant ERR-SAME-PRINCIPAL  (err u800))
(define-constant ERR-EXISTS          (err u801))
(define-constant ERR-NO-SCHEDULE     (err u802))
(define-constant ERR-NOT-GRANTOR     (err u803))
(define-constant ERR-NOT-BENEFICIARY (err u804))
(define-constant ERR-CLIFF-PASSED    (err u805))
(define-constant ERR-NOTHING-DUE     (err u806))
(define-constant ERR-ZERO-PARAM      (err u807))
(define-constant ERR-TRANSFER-FAIL   (err u808))

;;  Storage 

(define-map schedules
    { grantor: principal, beneficiary: principal }
    {
        total-grant:  uint,   ;; total STX locked
        claimed:      uint,   ;; STX already withdrawn
        cliff-block:  uint,   ;; block at which vesting begins
        duration:     uint,   ;; blocks over which full grant vests after cliff
        created-at:   uint
    }
)

;; Read-Only 

(define-read-only (get-schedule (grantor principal) (beneficiary principal))
    (map-get? schedules { grantor: grantor, beneficiary: beneficiary })
)

(define-read-only (preview-claimable (grantor principal) (beneficiary principal))
    (match (map-get? schedules { grantor: grantor, beneficiary: beneficiary })
        s (ok (compute-claimable s))
        (err ERR-NO-SCHEDULE)
    )
)

;;  Private Helpers

;; Clarity has no built-in min implement it explicitly
(define-private (uint-min (a uint) (b uint))
    (if (<= a b) a b)
)

;; Compute total vested STX at the current block height.
;; Returns 0 if cliff has not yet been reached.
;; After cliff: linearly interpolates between 0 and total-grant over duration blocks.
(define-private (compute-vested (s {
        total-grant: uint, claimed: uint,
        cliff-block: uint, duration: uint,
        created-at:  uint }))
    (if (< block-height (get cliff-block s))
        u0
        (let (
            (elapsed (uint-min
                (- block-height (get cliff-block s))
                (get duration s)))
        )
            (/ (* (get total-grant s) elapsed) (get duration s))
        )
    )
)

;; Compute how much a beneficiary can withdraw right now
;; (vested so far minus what has already been claimed).
(define-private (compute-claimable (s {
        total-grant: uint, claimed: uint,
        cliff-block: uint, duration: uint,
        created-at:  uint }))
    (let ((vested (compute-vested s)))
        (if (> vested (get claimed s))
            (- vested (get claimed s))
            u0
        )
    )
)

;; Public Functions

;; Grantor locks STX and registers a vesting schedule for a beneficiary.
;; cliff-blocks: how many blocks from now until vesting begins.
;; vest-duration: how many blocks after the cliff until 100% is vested.
(define-public (create-schedule
    (beneficiary   principal)
    (total-grant   uint)
    (cliff-blocks  uint)
    (vest-duration uint))
    (begin
        (asserts! (not (is-eq tx-sender beneficiary)) ERR-SAME-PRINCIPAL)
        (asserts! (> total-grant u0)    ERR-ZERO-PARAM)
        (asserts! (> vest-duration u0)  ERR-ZERO-PARAM)
        (asserts!
            (is-none (map-get? schedules { grantor: tx-sender, beneficiary: beneficiary }))
            ERR-EXISTS)
        (try! (stx-transfer? total-grant tx-sender (as-contract tx-sender)))
        (map-set schedules
            { grantor: tx-sender, beneficiary: beneficiary }
            {
                total-grant:  total-grant,
                claimed:      u0,
                cliff-block:  (+ block-height cliff-blocks),
                duration:     vest-duration,
                created-at:   block-height
            }
        )
        (ok true)
    )
)

;; Beneficiary pulls all currently claimable STX.
;; Schedule record is deleted automatically when fully claimed.
(define-public (withdraw (grantor principal))
    (let (
        (key { grantor: grantor, beneficiary: tx-sender })
        (s   (unwrap! (map-get? schedules key) ERR-NO-SCHEDULE))
        (due (compute-claimable s))
    )
        (asserts! (> due u0) ERR-NOTHING-DUE)
        (let ((new-claimed (+ (get claimed s) due)))
            (if (>= new-claimed (get total-grant s))
                (map-delete schedules key)
                (map-set schedules key (merge s { claimed: new-claimed }))
            )
            (as-contract (stx-transfer? due tx-sender tx-sender))
        )
    )
)

;; Grantor revokes a schedule before the cliff block is reached.
;; Returns all locked STX to the grantor; deletes the schedule.
;; Once vesting has begun (cliff passed) this function is permanently blocked.
(define-public (revoke (beneficiary principal))
    (let (
        (key { grantor: tx-sender, beneficiary: beneficiary })
        (s   (unwrap! (map-get? schedules key) ERR-NO-SCHEDULE))
    )
        (asserts! (< block-height (get cliff-block s)) ERR-CLIFF-PASSED)
        (let ((unspent (- (get total-grant s) (get claimed s))))
            (map-delete schedules key)
            (as-contract (stx-transfer? unspent tx-sender tx-sender))
        )
    )
)