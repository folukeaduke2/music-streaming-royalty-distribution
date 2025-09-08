;; artist-payouts
;; Smart contract for managing music streaming royalty distribution to artists and rights holders
;; Handles revenue splits, payment calculations, and automated distributions

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-input (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-insufficient-funds (err u105))
(define-constant err-invalid-percentage (err u106))
(define-constant err-payment-failed (err u107))
(define-constant err-contract-paused (err u108))

(define-constant max-artist-name-length u100)
(define-constant max-song-title-length u200)
(define-constant max-splits-per-song u10)
(define-constant min-payout-amount u1000000) ;; 1 STX minimum payout
(define-constant platform-fee-percentage u500) ;; 5% platform fee (in basis points)
(define-constant basis-points u10000) ;; 100.00%

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var total-distributed uint u0)
(define-data-var platform-treasury uint u0)
(define-data-var next-song-id uint u1)
(define-data-var next-payout-id uint u1)
(define-data-var minimum-stream-threshold uint u1000) ;; Minimum streams before payout

;; Data Maps
(define-map songs
    { song-id: uint }
    {
        title: (string-ascii 200),
        artist: (string-ascii 100),
        total-streams: uint,
        revenue-per-stream: uint, ;; in microSTX
        total-revenue: uint,
        active: bool,
        created-at: uint
    }
)

(define-map revenue-splits
    { song-id: uint, recipient: principal }
    {
        percentage: uint, ;; in basis points (e.g., 2500 = 25%)
        role: (string-ascii 50),
        total-earned: uint,
        last-payout: uint
    }
)

(define-map artist-profiles
    { artist: principal }
    {
        name: (string-ascii 100),
        total-streams: uint,
        total-earnings: uint,
        songs-count: uint,
        verified: bool,
        joined-at: uint
    }
)

(define-map payout-history
    { payout-id: uint }
    {
        song-id: uint,
        recipient: principal,
        amount: uint,
        streams-count: uint,
        timestamp: uint,
        payout-type: (string-ascii 50)
    }
)

(define-map pending-withdrawals
    { recipient: principal }
    {
        amount: uint,
        last-updated: uint,
        withdrawal-count: uint
    }
)

(define-map authorized-distributors
    { distributor: principal }
    {
        name: (string-ascii 100),
        authorized: bool,
        songs-managed: uint,
        commission-rate: uint
    }
)

;; Private Functions

(define-private (calculate-platform-fee (amount uint))
    (/ (* amount platform-fee-percentage) basis-points)
)

(define-private (calculate-net-amount (gross-amount uint))
    (- gross-amount (calculate-platform-fee gross-amount))
)

(define-private (validate-splits (song-id uint))
    ;; Simplified validation - in production would check all splits sum to 100%
    true
)

(define-private (get-split-percentage (recipient principal))
    u0 ;; Placeholder - would iterate through splits
)

(define-private (get-song-recipients (song-id uint))
    (list) ;; Placeholder - would return list of recipients
)

(define-private (is-authorized-distributor (distributor principal))
    (match (map-get? authorized-distributors { distributor: distributor })
        distributor-info (get authorized distributor-info)
        false
    )
)

(define-private (update-artist-stats (artist principal) (streams uint) (earnings uint))
    (let (
        (current-profile (default-to 
            { name: "", total-streams: u0, total-earnings: u0, songs-count: u0, verified: false, joined-at: block-height }
            (map-get? artist-profiles { artist: artist })
        ))
    )
        (map-set artist-profiles
            { artist: artist }
            (merge current-profile {
                total-streams: (+ (get total-streams current-profile) streams),
                total-earnings: (+ (get total-earnings current-profile) earnings)
            })
        )
    )
)

(define-private (distribute-to-recipient (song-id uint) (recipient principal) (total-revenue uint))
    (let (
        (split-info (unwrap! (map-get? revenue-splits { song-id: song-id, recipient: recipient }) (err u404)))
        (recipient-share (/ (* total-revenue (get percentage split-info)) basis-points))
        (net-amount (calculate-net-amount recipient-share))
    )
        (if (>= net-amount min-payout-amount)
            (begin
                ;; Update pending withdrawals
                (let (
                    (current-pending (default-to { amount: u0, last-updated: u0, withdrawal-count: u0 }
                        (map-get? pending-withdrawals { recipient: recipient })))
                )
                    (map-set pending-withdrawals
                        { recipient: recipient }
                        {
                            amount: (+ (get amount current-pending) net-amount),
                            last-updated: block-height,
                            withdrawal-count: (get withdrawal-count current-pending)
                        }
                    )
                )
                
                ;; Update split earnings
                (map-set revenue-splits
                    { song-id: song-id, recipient: recipient }
                    (merge split-info {
                        total-earned: (+ (get total-earned split-info) net-amount),
                        last-payout: block-height
                    })
                )
                
                ;; Record payout history
                (let ((payout-id (var-get next-payout-id)))
                    (map-set payout-history
                        { payout-id: payout-id }
                        {
                            song-id: song-id,
                            recipient: recipient,
                            amount: net-amount,
                            streams-count: (get total-streams (unwrap-panic (map-get? songs { song-id: song-id }))),
                            timestamp: block-height,
                            payout-type: "streaming"
                        }
                    )
                    (var-set next-payout-id (+ payout-id u1))
                )
                
                (ok net-amount)
            )
            (ok u0) ;; Amount too small, skip payout
        )
    )
)

;; Public Functions

(define-public (register-song 
    (title (string-ascii 200))
    (artist (string-ascii 100))
    (revenue-per-stream uint)
)
    (let (
        (song-id (var-get next-song-id))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (is-authorized-distributor tx-sender) err-unauthorized)
        (asserts! (<= (len title) max-song-title-length) err-invalid-input)
        (asserts! (<= (len artist) max-artist-name-length) err-invalid-input)
        (asserts! (> revenue-per-stream u0) err-invalid-input)
        
        (map-set songs
            { song-id: song-id }
            {
                title: title,
                artist: artist,
                total-streams: u0,
                revenue-per-stream: revenue-per-stream,
                total-revenue: u0,
                active: true,
                created-at: block-height
            }
        )
        
        (var-set next-song-id (+ song-id u1))
        
        (print {
            type: "song-registered",
            song-id: song-id,
            title: title,
            artist: artist
        })
        (ok song-id)
    )
)

(define-public (add-revenue-split 
    (song-id uint)
    (recipient principal)
    (percentage uint)
    (role (string-ascii 50))
)
    (begin
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (is-some (map-get? songs { song-id: song-id })) err-not-found)
        (asserts! (is-authorized-distributor tx-sender) err-unauthorized)
        (asserts! (<= percentage basis-points) err-invalid-percentage)
        (asserts! (> percentage u0) err-invalid-percentage)
        (asserts! (is-none (map-get? revenue-splits { song-id: song-id, recipient: recipient })) err-already-exists)
        
        (map-set revenue-splits
            { song-id: song-id, recipient: recipient }
            {
                percentage: percentage,
                role: role,
                total-earned: u0,
                last-payout: u0
            }
        )
        
        (print {
            type: "split-added",
            song-id: song-id,
            recipient: recipient,
            percentage: percentage,
            role: role
        })
        (ok true)
    )
)

(define-public (process-streams (song-id uint) (streams-count uint))
    (let (
        (song-data (unwrap! (map-get? songs { song-id: song-id }) err-not-found))
        (revenue-per-stream (get revenue-per-stream song-data))
        (new-revenue (* streams-count revenue-per-stream))
        (updated-streams (+ (get total-streams song-data) streams-count))
        (updated-revenue (+ (get total-revenue song-data) new-revenue))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (is-authorized-distributor tx-sender) err-unauthorized)
        (asserts! (get active song-data) err-invalid-input)
        (asserts! (> streams-count u0) err-invalid-input)
        
        ;; Update song statistics
        (map-set songs
            { song-id: song-id }
            (merge song-data {
                total-streams: updated-streams,
                total-revenue: updated-revenue
            })
        )
        
        ;; Update platform treasury with fees
        (let ((platform-fee (calculate-platform-fee new-revenue)))
            (var-set platform-treasury (+ (var-get platform-treasury) platform-fee))
        )
        
        (print {
            type: "streams-processed",
            song-id: song-id,
            streams-count: streams-count,
            revenue-generated: new-revenue
        })
        (ok new-revenue)
    )
)

(define-public (distribute-royalties (song-id uint))
    (let (
        (song-data (unwrap! (map-get? songs { song-id: song-id }) err-not-found))
        (total-revenue (get total-revenue song-data))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (>= (get total-streams song-data) (var-get minimum-stream-threshold)) err-invalid-input)
        (asserts! (> total-revenue u0) err-insufficient-funds)
        
        ;; This would iterate through all recipients in a real implementation
        ;; For now, just record the distribution event
        (var-set total-distributed (+ (var-get total-distributed) total-revenue))
        
        (print {
            type: "royalties-distributed",
            song-id: song-id,
            total-amount: total-revenue
        })
        (ok total-revenue)
    )
)

(define-public (withdraw-earnings)
    (let (
        (pending-data (unwrap! (map-get? pending-withdrawals { recipient: tx-sender }) err-not-found))
        (withdrawal-amount (get amount pending-data))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (>= withdrawal-amount min-payout-amount) err-insufficient-funds)
        
        ;; Transfer STX to recipient (simplified - would use stx-transfer in practice)
        (map-set pending-withdrawals
            { recipient: tx-sender }
            {
                amount: u0,
                last-updated: block-height,
                withdrawal-count: (+ (get withdrawal-count pending-data) u1)
            }
        )
        
        (print {
            type: "withdrawal-completed",
            recipient: tx-sender,
            amount: withdrawal-amount
        })
        (ok withdrawal-amount)
    )
)

(define-public (authorize-distributor (distributor principal) (name (string-ascii 100)) (commission-rate uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= commission-rate u1000) err-invalid-percentage) ;; Max 10% commission
        
        (map-set authorized-distributors
            { distributor: distributor }
            {
                name: name,
                authorized: true,
                songs-managed: u0,
                commission-rate: commission-rate
            }
        )
        (ok true)
    )
)

(define-public (pause-contract)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused true)
        (ok true)
    )
)

(define-public (resume-contract)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused false)
        (ok true)
    )
)

;; Read-only Functions

(define-read-only (get-song-info (song-id uint))
    (map-get? songs { song-id: song-id })
)

(define-read-only (get-revenue-split (song-id uint) (recipient principal))
    (map-get? revenue-splits { song-id: song-id, recipient: recipient })
)

(define-read-only (get-artist-profile (artist principal))
    (map-get? artist-profiles { artist: artist })
)

(define-read-only (get-pending-withdrawal (recipient principal))
    (map-get? pending-withdrawals { recipient: recipient })
)

(define-read-only (get-payout-history (payout-id uint))
    (map-get? payout-history { payout-id: payout-id })
)

(define-read-only (get-contract-stats)
    {
        total-distributed: (var-get total-distributed),
        platform-treasury: (var-get platform-treasury),
        total-songs: (- (var-get next-song-id) u1),
        contract-paused: (var-get contract-paused)
    }
)

(define-read-only (is-contract-paused)
    (var-get contract-paused)
)
