;; stream-tracker
;; Smart contract for tracking and validating music streams for royalty distribution
;; Records stream events, validates listening sessions, and prevents fraud

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-input (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-invalid-stream (err u105))
(define-constant err-duplicate-stream (err u106))
(define-constant err-contract-paused (err u107))
(define-constant err-rate-limited (err u108))
(define-constant err-invalid-duration (err u109))

(define-constant min-stream-duration u30) ;; 30 seconds minimum for valid stream
(define-constant max-stream-duration u3600) ;; 1 hour maximum stream duration
(define-constant max-streams-per-user-per-hour u100)
(define-constant max-daily-streams-per-song u10000)
(define-constant fraud-threshold-percentage u2000) ;; 20% suspicious activity threshold
(define-constant min-listening-gap u10) ;; 10 seconds minimum between streams

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var total-streams-recorded uint u0)
(define-data-var next-stream-id uint u1)
(define-data-var fraud-detection-enabled bool true)
(define-data-var stream-validation-strict bool true)
(define-data-var daily-stream-limit uint u50000)

;; Data Maps
(define-map stream-records
    { stream-id: uint }
    {
        song-id: uint,
        listener: principal,
        platform: (string-ascii 50),
        duration: uint,
        timestamp: uint,
        ip-hash: (buff 32),
        user-agent-hash: (buff 32),
        validated: bool,
        fraud-score: uint
    }
)

(define-map song-stream-stats
    { song-id: uint }
    {
        total-streams: uint,
        unique-listeners: uint,
        total-duration: uint,
        last-stream: uint,
        daily-streams: uint,
        fraud-flags: uint,
        revenue-generated: uint
    }
)

(define-map listener-activity
    { listener: principal }
    {
        total-streams: uint,
        last-stream-time: uint,
        hourly-stream-count: uint,
        hour-window-start: uint,
        suspicious-activity-score: uint,
        verified-listener: bool,
        registration-date: uint
    }
)

(define-map daily-stream-counts
    { song-id: uint, date: uint }
    {
        stream-count: uint,
        unique-listeners: uint,
        total-duration: uint,
        fraud-detected: uint
    }
)

(define-map platform-integrations
    { platform: (string-ascii 50) }
    {
        name: (string-ascii 100),
        authorized: bool,
        api-key-hash: (buff 32),
        streams-submitted: uint,
        fraud-rate: uint,
        last-active: uint
    }
)

(define-map fraud-patterns
    { pattern-id: uint }
    {
        description: (string-ascii 200),
        detection-rule: (string-ascii 500),
        severity: uint,
        active: bool,
        matches-found: uint
    }
)

(define-map listener-sessions
    { listener: principal, session-id: uint }
    {
        start-time: uint,
        end-time: (optional uint),
        songs-played: uint,
        total-duration: uint,
        platform: (string-ascii 50),
        active: bool
    }
)

;; Private Functions

(define-private (is-authorized-platform (platform (string-ascii 50)))
    (match (map-get? platform-integrations { platform: platform })
        platform-info (get authorized platform-info)
        false
    )
)

(define-private (calculate-fraud-score (listener principal) (song-id uint) (duration uint) (timestamp uint))
    (let (
        (listener-data (default-to 
            { total-streams: u0, last-stream-time: u0, hourly-stream-count: u0, hour-window-start: u0, suspicious-activity-score: u0, verified-listener: false, registration-date: block-height }
            (map-get? listener-activity { listener: listener })
        ))
        (time-gap (- timestamp (get last-stream-time listener-data)))
        (hourly-count (get hourly-stream-count listener-data))
    )
        (let (
            (gap-score (if (< time-gap min-listening-gap) u25 u0))
            (duration-score (if (or (< duration min-stream-duration) (> duration max-stream-duration)) u30 u0))
            (frequency-score (if (> hourly-count max-streams-per-user-per-hour) u20 u0))
            (pattern-score (if (is-eq (mod timestamp u60) u0) u15 u0)) ;; Suspicious if always on minute boundaries
        )
            (+ gap-score duration-score frequency-score pattern-score)
        )
    )
)

(define-private (update-listener-activity (listener principal) (timestamp uint))
    (let (
        (current-hour (/ timestamp u3600))
        (listener-data (default-to 
            { total-streams: u0, last-stream-time: u0, hourly-stream-count: u0, hour-window-start: current-hour, suspicious-activity-score: u0, verified-listener: false, registration-date: block-height }
            (map-get? listener-activity { listener: listener })
        ))
        (last-hour-window (get hour-window-start listener-data))
    )
        (let (
            (is-new-hour (> current-hour last-hour-window))
            (new-hourly-count (if is-new-hour u1 (+ (get hourly-stream-count listener-data) u1)))
            (new-hour-start (if is-new-hour current-hour last-hour-window))
        )
            (map-set listener-activity
                { listener: listener }
                (merge listener-data {
                    total-streams: (+ (get total-streams listener-data) u1),
                    last-stream-time: timestamp,
                    hourly-stream-count: new-hourly-count,
                    hour-window-start: new-hour-start
                })
            )
        )
    )
)

(define-private (update-song-stats (song-id uint) (duration uint) (is-fraud bool))
    (let (
        (current-stats (default-to 
            { total-streams: u0, unique-listeners: u0, total-duration: u0, last-stream: u0, daily-streams: u0, fraud-flags: u0, revenue-generated: u0 }
            (map-get? song-stream-stats { song-id: song-id })
        ))
        (fraud-increment (if is-fraud u1 u0))
    )
        (map-set song-stream-stats
            { song-id: song-id }
            (merge current-stats {
                total-streams: (+ (get total-streams current-stats) u1),
                total-duration: (+ (get total-duration current-stats) duration),
                last-stream: block-height,
                fraud-flags: (+ (get fraud-flags current-stats) fraud-increment)
            })
        )
    )
)

(define-private (validate-stream-parameters (song-id uint) (duration uint) (timestamp uint))
    (and
        (> song-id u0)
        (>= duration min-stream-duration)
        (<= duration max-stream-duration)
        (> timestamp u0)
        (<= timestamp (+ block-height u100)) ;; Stream timestamp shouldn't be too far in future
    )
)

(define-private (detect-duplicate-stream (listener principal) (song-id uint) (timestamp uint))
    (let (
        (listener-data (map-get? listener-activity { listener: listener }))
    )
        (match listener-data
            data (let (
                (last-stream-time (get last-stream-time data))
                (time-gap (- timestamp last-stream-time))
            )
                (< time-gap min-listening-gap)
            )
            false
        )
    )
)

(define-private (update-daily-stats (song-id uint) (duration uint) (is-fraud bool))
    (let (
        (today (/ block-height u144)) ;; Rough daily blocks approximation
        (current-daily (default-to 
            { stream-count: u0, unique-listeners: u0, total-duration: u0, fraud-detected: u0 }
            (map-get? daily-stream-counts { song-id: song-id, date: today })
        ))
        (fraud-increment (if is-fraud u1 u0))
    )
        (map-set daily-stream-counts
            { song-id: song-id, date: today }
            (merge current-daily {
                stream-count: (+ (get stream-count current-daily) u1),
                total-duration: (+ (get total-duration current-daily) duration),
                fraud-detected: (+ (get fraud-detected current-daily) fraud-increment)
            })
        )
    )
)

;; Public Functions

(define-public (record-stream 
    (song-id uint)
    (listener principal)
    (platform (string-ascii 50))
    (duration uint)
    (ip-hash (buff 32))
    (user-agent-hash (buff 32))
)
    (let (
        (stream-id (var-get next-stream-id))
        (timestamp block-height)
        (fraud-score (calculate-fraud-score listener song-id duration timestamp))
        (is-fraud (> fraud-score u50))
        (is-duplicate (detect-duplicate-stream listener song-id timestamp))
    )
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        (asserts! (is-authorized-platform platform) err-unauthorized)
        (asserts! (validate-stream-parameters song-id duration timestamp) err-invalid-input)
        (asserts! (not is-duplicate) err-duplicate-stream)
        
        ;; Record the stream
        (map-set stream-records
            { stream-id: stream-id }
            {
                song-id: song-id,
                listener: listener,
                platform: platform,
                duration: duration,
                timestamp: timestamp,
                ip-hash: ip-hash,
                user-agent-hash: user-agent-hash,
                validated: (not is-fraud),
                fraud-score: fraud-score
            }
        )
        
        ;; Update statistics
        (update-listener-activity listener timestamp)
        (update-song-stats song-id duration is-fraud)
        (update-daily-stats song-id duration is-fraud)
        
        ;; Update counters
        (var-set next-stream-id (+ stream-id u1))
        (var-set total-streams-recorded (+ (var-get total-streams-recorded) u1))
        
        (print {
            type: "stream-recorded",
            stream-id: stream-id,
            song-id: song-id,
            listener: listener,
            duration: duration,
            fraud-score: fraud-score,
            validated: (not is-fraud)
        })
        
        (ok stream-id)
    )
)

(define-public (validate-stream (stream-id uint))
    (let (
        (stream-data (unwrap! (map-get? stream-records { stream-id: stream-id }) err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (not (get validated stream-data)) err-already-exists)
        
        (map-set stream-records
            { stream-id: stream-id }
            (merge stream-data { validated: true })
        )
        
        (print {
            type: "stream-validated",
            stream-id: stream-id,
            song-id: (get song-id stream-data)
        })
        (ok true)
    )
)

(define-public (flag-fraudulent-stream (stream-id uint) (reason (string-ascii 200)))
    (let (
        (stream-data (unwrap! (map-get? stream-records { stream-id: stream-id }) err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        
        (map-set stream-records
            { stream-id: stream-id }
            (merge stream-data { 
                validated: false,
                fraud-score: u100
            })
        )
        
        ;; Update fraud statistics
        (update-song-stats (get song-id stream-data) u0 true)
        
        (print {
            type: "stream-flagged",
            stream-id: stream-id,
            reason: reason
        })
        (ok true)
    )
)

(define-public (register-platform 
    (platform (string-ascii 50))
    (name (string-ascii 100))
    (api-key-hash (buff 32))
)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-none (map-get? platform-integrations { platform: platform })) err-already-exists)
        
        (map-set platform-integrations
            { platform: platform }
            {
                name: name,
                authorized: true,
                api-key-hash: api-key-hash,
                streams-submitted: u0,
                fraud-rate: u0,
                last-active: block-height
            }
        )
        (ok true)
    )
)

(define-public (deauthorize-platform (platform (string-ascii 50)))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-some (map-get? platform-integrations { platform: platform })) err-not-found)
        
        (map-set platform-integrations
            { platform: platform }
            (merge (unwrap-panic (map-get? platform-integrations { platform: platform }))
                   { authorized: false }
            )
        )
        (ok true)
    )
)

(define-public (bulk-validate-streams (stream-ids (list 100 uint)))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (not (var-get contract-paused)) err-contract-paused)
        
        ;; This would validate multiple streams in one transaction
        (print {
            type: "bulk-validation",
            stream-count: (len stream-ids)
        })
        (ok (len stream-ids))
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

(define-public (toggle-fraud-detection)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set fraud-detection-enabled (not (var-get fraud-detection-enabled)))
        (ok (var-get fraud-detection-enabled))
    )
)

;; Read-only Functions

(define-read-only (get-stream-record (stream-id uint))
    (map-get? stream-records { stream-id: stream-id })
)

(define-read-only (get-song-stats (song-id uint))
    (map-get? song-stream-stats { song-id: song-id })
)

(define-read-only (get-listener-activity (listener principal))
    (map-get? listener-activity { listener: listener })
)

(define-read-only (get-daily-stats (song-id uint) (date uint))
    (map-get? daily-stream-counts { song-id: song-id, date: date })
)

(define-read-only (get-platform-info (platform (string-ascii 50)))
    (map-get? platform-integrations { platform: platform })
)

(define-read-only (get-contract-stats)
    {
        total-streams: (var-get total-streams-recorded),
        next-stream-id: (var-get next-stream-id),
        contract-paused: (var-get contract-paused),
        fraud-detection-enabled: (var-get fraud-detection-enabled)
    }
)

(define-read-only (is-stream-valid (stream-id uint))
    (match (map-get? stream-records { stream-id: stream-id })
        stream-data (get validated stream-data)
        false
    )
)

(define-read-only (get-fraud-score (stream-id uint))
    (match (map-get? stream-records { stream-id: stream-id })
        stream-data (get fraud-score stream-data)
        u0
    )
)
