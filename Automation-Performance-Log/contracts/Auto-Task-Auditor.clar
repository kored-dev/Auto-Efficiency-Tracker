;; Auto-Task-Auditor.clar
;; Tracks automation task execution, performance metrics, and efficiency scoring

;; ===========================
;; CONSTANTS & ERROR CODES
;; ===========================

(define-constant CONTRACT-OWNER tx-sender)
(define-constant MAX-TASK-NAME-LEN u64)
(define-constant MAX-DESCRIPTION-LEN u256)
(define-constant MAX-CATEGORY-LEN u32)
(define-constant MAX-TASKS-PER-OWNER u100)
(define-constant EFFICIENCY-PRECISION u1000)
(define-constant MAX-BENCHMARK-DURATION u86400)
(define-constant MAX-REWARD-POINTS u10000)

(define-constant ERR-NOT-AUTHORIZED (err u100))
(define-constant ERR-TASK-NOT-FOUND (err u101))
(define-constant ERR-TASK-ALREADY-EXISTS (err u102))
(define-constant ERR-TASK-INACTIVE (err u103))
(define-constant ERR-TASK-ALREADY-RUNNING (err u104))
(define-constant ERR-NO-ACTIVE-RUN (err u105))
(define-constant ERR-INVALID-TASK-NAME (err u106))
(define-constant ERR-INVALID-DESCRIPTION (err u107))
(define-constant ERR-INVALID-CATEGORY (err u108))
(define-constant ERR-INVALID-BENCHMARK (err u109))
(define-constant ERR-INVALID-REWARD-POINTS (err u110))
(define-constant ERR-TASK-LIMIT-REACHED (err u111))
(define-constant ERR-ALREADY-PAUSED (err u112))
(define-constant ERR-NOT-PAUSED (err u113))
(define-constant ERR-ZERO-DURATION (err u114))
(define-constant ERR-CONTRACT-PAUSED (err u115))
(define-constant ERR-INVALID-THRESHOLD (err u116))
(define-constant ERR-RUN-NOT-FOUND (err u117))
(define-constant ERR-SELF-DELEGATION (err u118))
(define-constant ERR-OVERFLOW (err u119))
(define-constant ERR-INVALID-PRINCIPAL (err u120))

;; ===========================
;; DATA MAPS & VARS
;; ===========================

(define-data-var contract-paused bool false)
(define-data-var total-tasks-registered uint u0)
(define-data-var total-runs-completed uint u0)
(define-data-var total-runs-failed uint u0)
(define-data-var global-run-counter uint u0)

(define-map tasks
  { task-id: uint }
  {
    owner: principal,
    task-name: (string-ascii 64),
    description: (string-ascii 256),
    category: (string-ascii 32),
    is-active: bool,
    is-paused: bool,
    benchmark-duration: uint,
    reward-points-per-run: uint,
    total-runs: uint,
    successful-runs: uint,
    failed-runs: uint,
    total-duration: uint,
    best-duration: uint,
    worst-duration: uint,
    current-run-id: (optional uint),
    registered-at: uint,
    last-run-at: uint
  }
)

(define-map task-runs
  { run-id: uint }
  {
    task-id: uint,
    executor: principal,
    started-at: uint,
    completed-at: uint,
    duration: uint,
    status: (string-ascii 16),
    efficiency-score: uint,
    error-code: (optional uint)
  }
)

(define-map owner-task-index
  { owner: principal, index: uint }
  { task-id: uint }
)

(define-map owner-task-count
  { owner: principal }
  { count: uint }
)

(define-map task-name-registry
  { owner: principal, task-name: (string-ascii 64) }
  { task-id: uint }
)

(define-map efficiency-thresholds
  { task-id: uint }
  {
    excellent-threshold: uint,
    good-threshold: uint,
    poor-threshold: uint
  }
)

(define-map operator-delegates
  { owner: principal, delegate: principal }
  { authorized: bool, granted-at: uint }
)

(define-map principal-reward-ledger
  { principal: principal }
  {
    total-points: uint,
    lifetime-runs: uint,
    lifetime-successes: uint
  }
)

(define-map global-category-stats
  { category: (string-ascii 32) }
  {
    total-tasks: uint,
    total-runs: uint,
    total-successes: uint
  }
)

;; ===========================
;; PRIVATE HELPERS
;; ===========================

(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-valid-task-id (task-id uint))
  (and (> task-id u0) (<= task-id (var-get total-tasks-registered)))
)

(define-private (is-task-owner-or-delegate (task-id uint))
  (match (map-get? tasks { task-id: task-id })
    task-data
      (let ((owner (get owner task-data)))
        (or
          (is-eq tx-sender owner)
          (default-to false
            (get authorized
              (map-get? operator-delegates { owner: owner, delegate: tx-sender })
            )
          )
        )
      )
    false
  )
)

(define-private (compute-efficiency-score (actual-duration uint) (benchmark-duration uint))
  (if (or (is-eq actual-duration u0) (is-eq benchmark-duration u0))
    u0
    (let (
      (scaled-benchmark (* benchmark-duration EFFICIENCY-PRECISION))
      (raw-score (/ scaled-benchmark actual-duration))
    )
      (if (> raw-score (* u2 EFFICIENCY-PRECISION))
        (* u2 EFFICIENCY-PRECISION)
        raw-score
      )
    )
  )
)

(define-private (update-best-duration (current-best uint) (new-duration uint))
  (if (is-eq current-best u0)
    new-duration
    (if (< new-duration current-best)
      new-duration
      current-best
    )
  )
)

(define-private (update-worst-duration (current-worst uint) (new-duration uint))
  (if (> new-duration current-worst)
    new-duration
    current-worst
  )
)

(define-private (increment-global-run-counter)
  (let ((next-id (+ (var-get global-run-counter) u1)))
    (var-set global-run-counter next-id)
    next-id
  )
)

(define-private (update-category-stats (category (string-ascii 32)) (was-success bool))
  (let (
    (existing (default-to
      { total-tasks: u0, total-runs: u0, total-successes: u0 }
      (map-get? global-category-stats { category: category })
    ))
  )
    (map-set global-category-stats
      { category: category }
      {
        total-tasks: (get total-tasks existing),
        total-runs: (+ (get total-runs existing) u1),
        total-successes: (if was-success
          (+ (get total-successes existing) u1)
          (get total-successes existing)
        )
      }
    )
  )
)

(define-private (update-reward-ledger (executor principal) (points uint) (was-success bool))
  (let (
    (existing (default-to
      { total-points: u0, lifetime-runs: u0, lifetime-successes: u0 }
      (map-get? principal-reward-ledger { principal: executor })
    ))
  )
    (map-set principal-reward-ledger
      { principal: executor }
      {
        total-points: (+ (get total-points existing) points),
        lifetime-runs: (+ (get lifetime-runs existing) u1),
        lifetime-successes: (if was-success
          (+ (get lifetime-successes existing) u1)
          (get lifetime-successes existing)
        )
      }
    )
  )
)

;; ===========================
;; PUBLIC FUNCTIONS
;; ===========================

(define-public (register-task
    (task-name (string-ascii 64))
    (description (string-ascii 256))
    (category (string-ascii 32))
    (benchmark-duration uint)
    (reward-points-per-run uint)
  )
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (> (len task-name) u0) ERR-INVALID-TASK-NAME)
    (asserts! (<= (len task-name) MAX-TASK-NAME-LEN) ERR-INVALID-TASK-NAME)
    (asserts! (> (len description) u0) ERR-INVALID-DESCRIPTION)
    (asserts! (<= (len description) MAX-DESCRIPTION-LEN) ERR-INVALID-DESCRIPTION)
    (asserts! (> (len category) u0) ERR-INVALID-CATEGORY)
    (asserts! (<= (len category) MAX-CATEGORY-LEN) ERR-INVALID-CATEGORY)
    (asserts! (and (> benchmark-duration u0) (<= benchmark-duration MAX-BENCHMARK-DURATION)) ERR-INVALID-BENCHMARK)
    (asserts! (<= reward-points-per-run MAX-REWARD-POINTS) ERR-INVALID-REWARD-POINTS)
    (asserts! (is-none (map-get? task-name-registry { owner: tx-sender, task-name: task-name })) ERR-TASK-ALREADY-EXISTS)
    (let (
      (owner-count (default-to u0
        (get count (map-get? owner-task-count { owner: tx-sender }))
      ))
    )
      (asserts! (< owner-count MAX-TASKS-PER-OWNER) ERR-TASK-LIMIT-REACHED)
      (let (
        (new-task-id (+ (var-get total-tasks-registered) u1))
        (current-height stacks-block-height)
      )
        (map-set tasks
          { task-id: new-task-id }
          {
            owner: tx-sender,
            task-name: task-name,
            description: description,
            category: category,
            is-active: true,
            is-paused: false,
            benchmark-duration: benchmark-duration,
            reward-points-per-run: reward-points-per-run,
            total-runs: u0,
            successful-runs: u0,
            failed-runs: u0,
            total-duration: u0,
            best-duration: u0,
            worst-duration: u0,
            current-run-id: none,
            registered-at: current-height,
            last-run-at: u0
          }
        )
        (map-set task-name-registry
          { owner: tx-sender, task-name: task-name }
          { task-id: new-task-id }
        )
        (map-set owner-task-index
          { owner: tx-sender, index: owner-count }
          { task-id: new-task-id }
        )
        (map-set owner-task-count
          { owner: tx-sender }
          { count: (+ owner-count u1) }
        )
        (map-set efficiency-thresholds
          { task-id: new-task-id }
          {
            excellent-threshold: (* EFFICIENCY-PRECISION u2),
            good-threshold: (/ (* EFFICIENCY-PRECISION u3) u4),
            poor-threshold: (/ EFFICIENCY-PRECISION u2)
          }
        )
        (let (
          (cat-existing (default-to
            { total-tasks: u0, total-runs: u0, total-successes: u0 }
            (map-get? global-category-stats { category: category })
          ))
        )
          (map-set global-category-stats
            { category: category }
            {
              total-tasks: (+ (get total-tasks cat-existing) u1),
              total-runs: (get total-runs cat-existing),
              total-successes: (get total-successes cat-existing)
            }
          )
        )
        (var-set total-tasks-registered new-task-id)
        (ok new-task-id)
      )
    )
  )
)

(define-public (start-run (task-id uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-valid-task-id task-id) ERR-TASK-NOT-FOUND)
    (let ((task-data (unwrap! (map-get? tasks { task-id: task-id }) ERR-TASK-NOT-FOUND)))
      (asserts! (is-task-owner-or-delegate task-id) ERR-NOT-AUTHORIZED)
      (asserts! (get is-active task-data) ERR-TASK-INACTIVE)
      (asserts! (not (get is-paused task-data)) ERR-TASK-INACTIVE)
      (asserts! (is-none (get current-run-id task-data)) ERR-TASK-ALREADY-RUNNING)
      (let ((new-run-id (increment-global-run-counter)))
        (map-set task-runs
          { run-id: new-run-id }
          {
            task-id: task-id,
            executor: tx-sender,
            started-at: stacks-block-height,
            completed-at: u0,
            duration: u0,
            status: "running",
            efficiency-score: u0,
            error-code: none
          }
        )
        (map-set tasks
          { task-id: task-id }
          (merge task-data {
            current-run-id: (some new-run-id),
            last-run-at: stacks-block-height
          })
        )
        (ok new-run-id)
      )
    )
  )
)

(define-public (complete-run (task-id uint) (actual-duration uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-valid-task-id task-id) ERR-TASK-NOT-FOUND)
    (asserts! (> actual-duration u0) ERR-ZERO-DURATION)
    (let ((task-data (unwrap! (map-get? tasks { task-id: task-id }) ERR-TASK-NOT-FOUND)))
      (asserts! (is-task-owner-or-delegate task-id) ERR-NOT-AUTHORIZED)
      (asserts! (get is-active task-data) ERR-TASK-INACTIVE)
      ;; Guard against total-duration accumulation overflow
      (asserts!
        (<= actual-duration (- u340282366920938463463374607431768211455 (get total-duration task-data)))
        ERR-OVERFLOW
      )
      (let ((run-id (unwrap! (get current-run-id task-data) ERR-NO-ACTIVE-RUN)))
        (let ((run-data (unwrap! (map-get? task-runs { run-id: run-id }) ERR-RUN-NOT-FOUND)))
          (let (
            (eff-score (compute-efficiency-score actual-duration (get benchmark-duration task-data)))
            (reward-pts (get reward-points-per-run task-data))
          )
            (map-set task-runs
              { run-id: run-id }
              (merge run-data {
                completed-at: stacks-block-height,
                duration: actual-duration,
                status: "completed",
                efficiency-score: eff-score
              })
            )
            (map-set tasks
              { task-id: task-id }
              (merge task-data {
                current-run-id: none,
                total-runs: (+ (get total-runs task-data) u1),
                successful-runs: (+ (get successful-runs task-data) u1),
                total-duration: (+ (get total-duration task-data) actual-duration),
                best-duration: (update-best-duration (get best-duration task-data) actual-duration),
                worst-duration: (update-worst-duration (get worst-duration task-data) actual-duration)
              })
            )
            (var-set total-runs-completed (+ (var-get total-runs-completed) u1))
            (update-category-stats (get category task-data) true)
            (update-reward-ledger tx-sender reward-pts true)
            (ok { run-id: run-id, efficiency-score: eff-score, reward-points: reward-pts })
          )
        )
      )
    )
  )
)

(define-public (fail-run (task-id uint) (error-code uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-valid-task-id task-id) ERR-TASK-NOT-FOUND)
    (let ((task-data (unwrap! (map-get? tasks { task-id: task-id }) ERR-TASK-NOT-FOUND)))
      (asserts! (is-task-owner-or-delegate task-id) ERR-NOT-AUTHORIZED)
      (asserts! (get is-active task-data) ERR-TASK-INACTIVE)
      (let ((run-id (unwrap! (get current-run-id task-data) ERR-NO-ACTIVE-RUN)))
        (let ((run-data (unwrap! (map-get? task-runs { run-id: run-id }) ERR-RUN-NOT-FOUND)))
          (map-set task-runs
            { run-id: run-id }
            (merge run-data {
              completed-at: stacks-block-height,
              status: "failed",
              error-code: (some error-code)
            })
          )
          (map-set tasks
            { task-id: task-id }
            (merge task-data {
              current-run-id: none,
              total-runs: (+ (get total-runs task-data) u1),
              failed-runs: (+ (get failed-runs task-data) u1)
            })
          )
          (var-set total-runs-failed (+ (var-get total-runs-failed) u1))
          (update-category-stats (get category task-data) false)
          (update-reward-ledger tx-sender u0 false)
          (ok run-id)
        )
      )
    )
  )
)

(define-public (pause-task (task-id uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-valid-task-id task-id) ERR-TASK-NOT-FOUND)
    (let ((task-data (unwrap! (map-get? tasks { task-id: task-id }) ERR-TASK-NOT-FOUND)))
      (asserts! (is-task-owner-or-delegate task-id) ERR-NOT-AUTHORIZED)
      (asserts! (get is-active task-data) ERR-TASK-INACTIVE)
      (asserts! (not (get is-paused task-data)) ERR-ALREADY-PAUSED)
      (map-set tasks
        { task-id: task-id }
        (merge task-data { is-paused: true })
      )
      (ok true)
    )
  )
)

(define-public (resume-task (task-id uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-valid-task-id task-id) ERR-TASK-NOT-FOUND)
    (let ((task-data (unwrap! (map-get? tasks { task-id: task-id }) ERR-TASK-NOT-FOUND)))
      (asserts! (is-task-owner-or-delegate task-id) ERR-NOT-AUTHORIZED)
      (asserts! (get is-active task-data) ERR-TASK-INACTIVE)
      (asserts! (get is-paused task-data) ERR-NOT-PAUSED)
      (map-set tasks
        { task-id: task-id }
        (merge task-data { is-paused: false })
      )
      (ok true)
    )
  )
)

;; FIX - warning 1 & 2: task-id validated via is-valid-task-id before map-get?
(define-public (deactivate-task (task-id uint))
  (begin
    (asserts! (is-valid-task-id task-id) ERR-TASK-NOT-FOUND)
    (let ((task-data (unwrap! (map-get? tasks { task-id: task-id }) ERR-TASK-NOT-FOUND)))
      (asserts! (is-eq tx-sender (get owner task-data)) ERR-NOT-AUTHORIZED)
      (asserts! (get is-active task-data) ERR-TASK-INACTIVE)
      (map-set tasks
        { task-id: task-id }
        (merge task-data { is-active: false, current-run-id: none })
      )
      (ok true)
    )
  )
)

;; FIX - warning 3: task-id validated via is-valid-task-id before map-get?
(define-public (update-benchmark-duration (task-id uint) (new-benchmark uint))
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-valid-task-id task-id) ERR-TASK-NOT-FOUND)
    (asserts! (and (> new-benchmark u0) (<= new-benchmark MAX-BENCHMARK-DURATION)) ERR-INVALID-BENCHMARK)
    (let ((task-data (unwrap! (map-get? tasks { task-id: task-id }) ERR-TASK-NOT-FOUND)))
      (asserts! (is-eq tx-sender (get owner task-data)) ERR-NOT-AUTHORIZED)
      (asserts! (get is-active task-data) ERR-TASK-INACTIVE)
      (map-set tasks
        { task-id: task-id }
        (merge task-data { benchmark-duration: new-benchmark })
      )
      (ok true)
    )
  )
)

;; FIX - warning 4: task-id validated via is-valid-task-id before map-get?
(define-public (set-efficiency-thresholds
    (task-id uint)
    (excellent-threshold uint)
    (good-threshold uint)
    (poor-threshold uint)
  )
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-valid-task-id task-id) ERR-TASK-NOT-FOUND)
    (asserts! (> excellent-threshold good-threshold) ERR-INVALID-THRESHOLD)
    (asserts! (> good-threshold poor-threshold) ERR-INVALID-THRESHOLD)
    (asserts! (> poor-threshold u0) ERR-INVALID-THRESHOLD)
    (let ((task-data (unwrap! (map-get? tasks { task-id: task-id }) ERR-TASK-NOT-FOUND)))
      (asserts! (is-eq tx-sender (get owner task-data)) ERR-NOT-AUTHORIZED)
      (map-set efficiency-thresholds
        { task-id: task-id }
        {
          excellent-threshold: excellent-threshold,
          good-threshold: good-threshold,
          poor-threshold: poor-threshold
        }
      )
      (ok true)
    )
  )
)

(define-public (grant-operator-delegate (delegate principal))
  (begin
    (asserts! (not (is-eq tx-sender delegate)) ERR-SELF-DELEGATION)
    (map-set operator-delegates
      { owner: tx-sender, delegate: delegate }
      { authorized: true, granted-at: stacks-block-height }
    )
    (ok true)
  )
)

;; FIX - warning 5: delegate validated as non-self and non-contract-owner before map-set
(define-public (revoke-operator-delegate (delegate principal))
  (begin
    (asserts! (not (is-eq tx-sender delegate)) ERR-SELF-DELEGATION)
    (asserts! (not (is-eq delegate CONTRACT-OWNER)) ERR-INVALID-PRINCIPAL)
    (asserts!
      (default-to false
        (get authorized
          (map-get? operator-delegates { owner: tx-sender, delegate: delegate })
        )
      )
      ERR-NOT-AUTHORIZED
    )
    (map-set operator-delegates
      { owner: tx-sender, delegate: delegate }
      { authorized: false, granted-at: u0 }
    )
    (ok true)
  )
)

;; FIX - warning 6: task-id validated via is-valid-task-id before map-get?
(define-public (update-task-description
    (task-id uint)
    (new-description (string-ascii 256))
  )
  (begin
    (asserts! (not (var-get contract-paused)) ERR-CONTRACT-PAUSED)
    (asserts! (is-valid-task-id task-id) ERR-TASK-NOT-FOUND)
    (asserts! (> (len new-description) u0) ERR-INVALID-DESCRIPTION)
    (asserts! (<= (len new-description) MAX-DESCRIPTION-LEN) ERR-INVALID-DESCRIPTION)
    (let ((task-data (unwrap! (map-get? tasks { task-id: task-id }) ERR-TASK-NOT-FOUND)))
      (asserts! (is-eq tx-sender (get owner task-data)) ERR-NOT-AUTHORIZED)
      (asserts! (get is-active task-data) ERR-TASK-INACTIVE)
      (map-set tasks
        { task-id: task-id }
        (merge task-data { description: new-description })
      )
      (ok true)
    )
  )
)

;; ===========================
;; ADMIN FUNCTIONS
;; ===========================

(define-public (set-contract-pause (paused bool))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (var-set contract-paused paused)
    (ok paused)
  )
)

;; ===========================
;; READ-ONLY FUNCTIONS
;; ===========================

(define-read-only (get-task (task-id uint))
  (map-get? tasks { task-id: task-id })
)

(define-read-only (get-run (run-id uint))
  (map-get? task-runs { run-id: run-id })
)

(define-read-only (get-task-efficiency-thresholds (task-id uint))
  (map-get? efficiency-thresholds { task-id: task-id })
)

(define-read-only (get-owner-task-count (owner principal))
  (default-to u0
    (get count (map-get? owner-task-count { owner: owner }))
  )
)

(define-read-only (get-owner-task-at-index (owner principal) (index uint))
  (map-get? owner-task-index { owner: owner, index: index })
)

(define-read-only (get-task-by-name (owner principal) (task-name (string-ascii 64)))
  (map-get? task-name-registry { owner: owner, task-name: task-name })
)

(define-read-only (get-category-stats (category (string-ascii 32)))
  (map-get? global-category-stats { category: category })
)

(define-read-only (get-principal-rewards (user principal))
  (default-to
    { total-points: u0, lifetime-runs: u0, lifetime-successes: u0 }
    (map-get? principal-reward-ledger { principal: user })
  )
)

(define-read-only (get-delegate-status (owner principal) (delegate principal))
  (default-to false
    (get authorized
      (map-get? operator-delegates { owner: owner, delegate: delegate })
    )
  )
)

(define-read-only (compute-task-success-rate (task-id uint))
  (match (map-get? tasks { task-id: task-id })
    task-data
      (let ((total (get total-runs task-data)))
        (if (is-eq total u0)
          u0
          (/ (* (get successful-runs task-data) EFFICIENCY-PRECISION) total)
        )
      )
    u0
  )
)

(define-read-only (compute-task-average-duration (task-id uint))
  (match (map-get? tasks { task-id: task-id })
    task-data
      (let ((total (get total-runs task-data)))
        (if (is-eq total u0)
          u0
          (/ (get total-duration task-data) total)
        )
      )
    u0
  )
)

(define-read-only (get-efficiency-rating (task-id uint))
  (match (map-get? tasks { task-id: task-id })
    task-data
      (match (map-get? efficiency-thresholds { task-id: task-id })
        thresholds
          (let ((total-runs-count (get total-runs task-data)))
            (if (is-eq total-runs-count u0)
              "no-data"
              (let (
                (avg-dur (/ (get total-duration task-data) total-runs-count))
                (score (compute-efficiency-score avg-dur (get benchmark-duration task-data)))
              )
                (if (>= score (get excellent-threshold thresholds))
                  "excellent"
                  (if (>= score (get good-threshold thresholds))
                    "good"
                    (if (>= score (get poor-threshold thresholds))
                      "fair"
                      "poor"
                    )
                  )
                )
              )
            )
          )
        "no-thresholds"
      )
    "not-found"
  )
)

(define-read-only (get-contract-stats)
  {
    total-tasks: (var-get total-tasks-registered),
    total-completed: (var-get total-runs-completed),
    total-failed: (var-get total-runs-failed),
    global-run-counter: (var-get global-run-counter),
    is-paused: (var-get contract-paused)
  }
)

(define-read-only (get-task-performance-summary (task-id uint))
  (match (map-get? tasks { task-id: task-id })
    task-data
      (some {
        task-id: task-id,
        owner: (get owner task-data),
        task-name: (get task-name task-data),
        category: (get category task-data),
        is-active: (get is-active task-data),
        is-paused: (get is-paused task-data),
        total-runs: (get total-runs task-data),
        successful-runs: (get successful-runs task-data),
        failed-runs: (get failed-runs task-data),
        success-rate: (compute-task-success-rate task-id),
        average-duration: (compute-task-average-duration task-id),
        best-duration: (get best-duration task-data),
        worst-duration: (get worst-duration task-data),
        benchmark-duration: (get benchmark-duration task-data),
        efficiency-rating: (get-efficiency-rating task-id),
        registered-at: (get registered-at task-data),
        last-run-at: (get last-run-at task-data)
      })
    none
  )
)
