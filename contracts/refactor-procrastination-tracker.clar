;; refactor-procrastination-tracker
;; Measures the half-life of 'TODO: fix this later' comments
;; Tracks technical debt items and analyzes procrastination patterns

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-resolved (err u102))
(define-constant err-invalid-priority (err u103))
(define-constant err-unauthorized (err u104))

;; Data Variables
(define-data-var todo-counter uint u0)
(define-data-var total-resolved uint u0)
(define-data-var total-lifetime uint u0)

;; Priority levels: 1=Low, 2=Medium, 3=High, 4=Critical
(define-constant priority-low u1)
(define-constant priority-medium u2)
(define-constant priority-high u3)
(define-constant priority-critical u4)

;; Data Maps
(define-map todos
  { todo-id: uint }
  {
    creator: principal,
    description: (string-ascii 256),
    file-path: (string-ascii 128),
    line-number: uint,
    priority: uint,
    created-at: uint,
    resolved-at: (optional uint),
    resolved: bool,
    tags: (string-ascii 64)
  }
)

(define-map user-todo-count
  { user: principal }
  { active: uint, resolved: uint }
)

(define-map priority-stats
  { priority: uint }
  { count: uint, avg-lifetime: uint }
)

;; Read-only functions

(define-read-only (get-todo (todo-id uint))
  (ok (map-get? todos { todo-id: todo-id }))
)

(define-read-only (get-total-todos)
  (ok (var-get todo-counter))
)

(define-read-only (get-total-resolved)
  (ok (var-get total-resolved))
)

(define-read-only (get-resolution-rate)
  (let
    (
      (total (var-get todo-counter))
      (resolved (var-get total-resolved))
    )
    (if (is-eq total u0)
      (ok u0)
      (ok (/ (* resolved u100) total))
    )
  )
)

(define-read-only (get-average-lifetime)
  (let
    (
      (resolved (var-get total-resolved))
      (lifetime (var-get total-lifetime))
    )
    (if (is-eq resolved u0)
      (ok u0)
      (ok (/ lifetime resolved))
    )
  )
)

(define-read-only (get-user-stats (user principal))
  (ok (default-to 
    { active: u0, resolved: u0 }
    (map-get? user-todo-count { user: user })
  ))
)

(define-read-only (get-priority-stats (priority uint))
  (ok (map-get? priority-stats { priority: priority }))
)

(define-read-only (calculate-half-life)
  (let
    (
      (avg-lifetime (unwrap-panic (get-average-lifetime)))
    )
    (ok (/ avg-lifetime u2))
  )
)

(define-read-only (is-overdue (todo-id uint) (current-block uint))
  (match (map-get? todos { todo-id: todo-id })
    todo-data
    (let
      (
        (age (- current-block (get created-at todo-data)))
        (threshold (if (is-eq (get priority todo-data) priority-critical)
          u1000
          (if (is-eq (get priority todo-data) priority-high)
            u5000
            (if (is-eq (get priority todo-data) priority-medium)
              u10000
              u20000
            )
          )
        ))
      )
      (ok (and (not (get resolved todo-data)) (> age threshold)))
    )
    (err err-not-found)
  )
)

;; Public functions

(define-public (register-todo (description (string-ascii 256)) (file-path (string-ascii 128)) (line-number uint) (priority uint) (tags (string-ascii 64)))
  (let
    (
      (todo-id (+ (var-get todo-counter) u1))
      (sender tx-sender)
    )
    (asserts! (and (>= priority priority-low) (<= priority priority-critical)) err-invalid-priority)
    
    (map-set todos
      { todo-id: todo-id }
      {
        creator: sender,
        description: description,
        file-path: file-path,
        line-number: line-number,
        priority: priority,
        created-at: stacks-block-height,
        resolved-at: none,
        resolved: false,
        tags: tags
      }
    )
    
    (var-set todo-counter todo-id)
    
    (match (map-get? user-todo-count { user: sender })
      user-stats
      (map-set user-todo-count
        { user: sender }
        { active: (+ (get active user-stats) u1), resolved: (get resolved user-stats) }
      )
      (map-set user-todo-count
        { user: sender }
        { active: u1, resolved: u0 }
      )
    )
    
    (ok todo-id)
  )
)

(define-public (resolve-todo (todo-id uint))
  (let
    (
      (todo (unwrap! (map-get? todos { todo-id: todo-id }) err-not-found))
      (sender tx-sender)
    )
    (asserts! (is-eq (get creator todo) sender) err-unauthorized)
    (asserts! (not (get resolved todo)) err-already-resolved)
    
    (let
      (
        (lifetime (- stacks-block-height (get created-at todo)))
        (priority (get priority todo))
      )
      (map-set todos
        { todo-id: todo-id }
        (merge todo {
          resolved: true,
          resolved-at: (some stacks-block-height)
        })
      )
      
      (var-set total-resolved (+ (var-get total-resolved) u1))
      (var-set total-lifetime (+ (var-get total-lifetime) lifetime))
      
      (match (map-get? user-todo-count { user: sender })
        user-stats
        (map-set user-todo-count
          { user: sender }
          { active: (- (get active user-stats) u1), resolved: (+ (get resolved user-stats) u1) }
        )
        true
      )
      
      (match (map-get? priority-stats { priority: priority })
        stats
        (let
          (
            (new-count (+ (get count stats) u1))
            (new-avg (/ (+ (* (get avg-lifetime stats) (get count stats)) lifetime) new-count))
          )
          (map-set priority-stats
            { priority: priority }
            { count: new-count, avg-lifetime: new-avg }
          )
        )
        (map-set priority-stats
          { priority: priority }
          { count: u1, avg-lifetime: lifetime }
        )
      )
      
      (ok lifetime)
    )
  )
)

(define-public (update-priority (todo-id uint) (new-priority uint))
  (let
    (
      (todo (unwrap! (map-get? todos { todo-id: todo-id }) err-not-found))
    )
    (asserts! (is-eq (get creator todo) tx-sender) err-unauthorized)
    (asserts! (not (get resolved todo)) err-already-resolved)
    (asserts! (and (>= new-priority priority-low) (<= new-priority priority-critical)) err-invalid-priority)
    
    (map-set todos
      { todo-id: todo-id }
      (merge todo { priority: new-priority })
    )
    
    (ok true)
  )
)

(define-public (add-comment (todo-id uint) (comment (string-ascii 256)))
  (let
    (
      (todo (unwrap! (map-get? todos { todo-id: todo-id }) err-not-found))
    )
    (asserts! (is-eq (get creator todo) tx-sender) err-unauthorized)
    (ok true)
  )
)

;; title: refactor-procrastination-tracker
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

