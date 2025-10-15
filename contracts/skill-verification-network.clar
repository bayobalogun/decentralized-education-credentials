;; Skill Verification Network
;; Verify professional skills through peer assessment, enable employer skill validation, track continuous learning progress,
;; manage industry certifications, and provide career pathway guidance

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u401))
(define-constant ERR_NOT_FOUND (err u404))
(define-constant ERR_ALREADY_EXISTS (err u409))
(define-constant ERR_INVALID_INPUT (err u400))
(define-constant ERR_INSUFFICIENT_STAKE (err u402))
(define-constant ERR_ASSESSMENT_CLOSED (err u412))
(define-constant ERR_SELF_ASSESSMENT (err u413))

(define-constant MIN_STAKE_AMOUNT u1000000) ;; 1 STX in microSTX
(define-constant ASSESSMENT_DURATION u144) ;; ~24 hours in blocks
(define-constant MIN_ASSESSORS u3)
(define-constant REPUTATION_THRESHOLD u50)

;; Data Variables
(define-data-var next-skill-id uint u1)
(define-data-var next-assessment-id uint u1)
(define-data-var next-certification-id uint u1)
(define-data-var platform-fee-rate uint u250) ;; 2.5% in basis points

;; Data Maps
(define-map skills
    { skill-id: uint }
    {
        name: (string-ascii 100),
        category: (string-ascii 50),
        description: (string-ascii 500),
        created-by: principal,
        verified-count: uint,
        avg-score: uint,
        active: bool
    }
)

(define-map user-skills
    { user: principal, skill-id: uint }
    {
        proficiency-level: uint,
        verified: bool,
        last-assessed: uint,
        assessment-count: uint,
        avg-score: uint,
        reputation-points: uint
    }
)

(define-map skill-assessments
    { assessment-id: uint }
    {
        skill-id: uint,
        candidate: principal,
        assessor: principal,
        score: uint,
        feedback: (string-ascii 500),
        stake-amount: uint,
        created-at: uint,
        status: (string-ascii 20),
        verified: bool
    }
)

(define-map peer-assessments
    { assessment-id: uint }
    {
        skill-id: uint,
        candidate: principal,
        required-assessors: uint,
        current-assessors: uint,
        total-score: uint,
        stake-pool: uint,
        deadline: uint,
        status: (string-ascii 20),
        completion-reward: uint
    }
)

(define-map assessment-participants
    { assessment-id: uint, assessor: principal }
    {
        participated: bool,
        score-given: uint,
        stake-amount: uint
    }
)

(define-map employer-verifications
    { verification-id: uint }
    {
        employer: principal,
        candidate: principal,
        skill-id: uint,
        verified: bool,
        verification-date: uint,
        notes: (string-ascii 300)
    }
)

(define-map user-reputation
    { user: principal }
    {
        total-points: uint,
        successful-assessments: uint,
        failed-assessments: uint,
        skills-verified: uint,
        last-activity: uint
    }
)

(define-map industry-certifications
    { cert-id: uint }
    {
        name: (string-ascii 100),
        issuing-body: principal,
        required-skills: (list 10 uint),
        validity-period: uint,
        fee: uint,
        active: bool
    }
)

(define-map user-certifications
    { user: principal, cert-id: uint }
    {
        earned: bool,
        earned-date: uint,
        expiry-date: uint,
        verification-tx: (optional (buff 32))
    }
)

;; Private Functions
(define-private (is-contract-owner (user principal))
    (is-eq user CONTRACT_OWNER)
)

(define-private (get-current-time)
    stacks-block-height
)

(define-private (calculate-reputation-score (successful uint) (failed uint))
    (if (> (+ successful failed) u0)
        (* (/ (* successful u100) (+ successful failed)) u1)
        u0
    )
)

(define-private (has-sufficient-reputation (user principal))
    (let (
        (rep-data (default-to 
            { total-points: u0, successful-assessments: u0, failed-assessments: u0, skills-verified: u0, last-activity: u0 }
            (map-get? user-reputation { user: user })
        ))
    )
        (>= (get total-points rep-data) REPUTATION_THRESHOLD)
    )
)

(define-private (update-user-reputation (user principal) (points-change int) (successful bool))
    (let (
        (current-rep (default-to 
            { total-points: u0, successful-assessments: u0, failed-assessments: u0, skills-verified: u0, last-activity: u0 }
            (map-get? user-reputation { user: user })
        ))
        (new-points (if (> points-change 0) 
            (+ (get total-points current-rep) (to-uint points-change))
            (if (> (get total-points current-rep) (to-uint (* points-change -1)))
                (- (get total-points current-rep) (to-uint (* points-change -1)))
                u0
            )
        ))
    )
        (map-set user-reputation { user: user }
            (merge current-rep {
                total-points: new-points,
                successful-assessments: (if successful (+ (get successful-assessments current-rep) u1) (get successful-assessments current-rep)),
                failed-assessments: (if (not successful) (+ (get failed-assessments current-rep) u1) (get failed-assessments current-rep)),
                last-activity: (get-current-time)
            })
        )
    )
)

;; Public Functions

;; Create a new skill category
(define-public (create-skill (name (string-ascii 100)) (category (string-ascii 50)) (description (string-ascii 500)))
    (let (
        (skill-id (var-get next-skill-id))
    )
        (begin
            (map-set skills { skill-id: skill-id }
                {
                    name: name,
                    category: category,
                    description: description,
                    created-by: tx-sender,
                    verified-count: u0,
                    avg-score: u0,
                    active: true
                }
            )
            (var-set next-skill-id (+ skill-id u1))
            (ok skill-id)
        )
    )
)

;; Request peer assessment for a skill
(define-public (request-peer-assessment (skill-id uint) (stake-amount uint))
    (let (
        (assessment-id (var-get next-assessment-id))
        (current-time (get-current-time))
        (deadline (+ current-time ASSESSMENT_DURATION))
    )
        (if (and 
            (>= stake-amount MIN_STAKE_AMOUNT)
            (is-some (map-get? skills { skill-id: skill-id }))
        )
            (begin
                ;; Transfer stake to contract
                (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
                (map-set peer-assessments { assessment-id: assessment-id }
                    {
                        skill-id: skill-id,
                        candidate: tx-sender,
                        required-assessors: MIN_ASSESSORS,
                        current-assessors: u0,
                        total-score: u0,
                        stake-pool: stake-amount,
                        deadline: deadline,
                        status: "open",
                        completion-reward: (/ stake-amount MIN_ASSESSORS)
                    }
                )
                (var-set next-assessment-id (+ assessment-id u1))
                (ok assessment-id)
            )
            ERR_INSUFFICIENT_STAKE
        )
    )
)

;; Participate in peer assessment
(define-public (assess-peer (assessment-id uint) (score uint) (feedback (string-ascii 500)) (stake-amount uint))
    (let (
        (assessment (map-get? peer-assessments { assessment-id: assessment-id }))
        (current-time (get-current-time))
    )
        (if (and
            (is-some assessment)
            (>= stake-amount MIN_STAKE_AMOUNT)
            (<= current-time (get deadline (unwrap-panic assessment)))
            (is-eq (get status (unwrap-panic assessment)) "open")
            (not (is-eq tx-sender (get candidate (unwrap-panic assessment))))
            (has-sufficient-reputation tx-sender)
            (<= score u100) ;; Score out of 100
        )
            (let (
                (assessment-data (unwrap-panic assessment))
                (new-assessor-count (+ (get current-assessors assessment-data) u1))
                (new-total-score (+ (get total-score assessment-data) score))
                (new-stake-pool (+ (get stake-pool assessment-data) stake-amount))
            )
                (begin
                    ;; Transfer assessor stake
                    (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
                    ;; Record individual assessment
                    (map-set skill-assessments { assessment-id: (var-get next-assessment-id) }
                        {
                            skill-id: (get skill-id assessment-data),
                            candidate: (get candidate assessment-data),
                            assessor: tx-sender,
                            score: score,
                            feedback: feedback,
                            stake-amount: stake-amount,
                            created-at: current-time,
                            status: "submitted",
                            verified: false
                        }
                    )
                    ;; Record participation
                    (map-set assessment-participants { assessment-id: assessment-id, assessor: tx-sender }
                        {
                            participated: true,
                            score-given: score,
                            stake-amount: stake-amount
                        }
                    )
                    ;; Update peer assessment
                    (map-set peer-assessments { assessment-id: assessment-id }
                        (merge assessment-data {
                            current-assessors: new-assessor-count,
                            total-score: new-total-score,
                            stake-pool: new-stake-pool,
                            status: (if (>= new-assessor-count (get required-assessors assessment-data)) "completed" "open")
                        })
                    )
                    (var-set next-assessment-id (+ (var-get next-assessment-id) u1))
                    (ok true)
                )
            )
            ERR_UNAUTHORIZED
        )
    )
)

;; Finalize peer assessment and distribute rewards
(define-public (finalize-assessment (assessment-id uint))
    (let (
        (assessment (map-get? peer-assessments { assessment-id: assessment-id }))
    )
        (if (and
            (is-some assessment)
            (is-eq (get status (unwrap-panic assessment)) "completed")
        )
            (let (
                (assessment-data (unwrap-panic assessment))
                (avg-score (/ (get total-score assessment-data) (get current-assessors assessment-data)))
                (candidate (get candidate assessment-data))
                (skill-id (get skill-id assessment-data))
                (reward-per-assessor (/ (get stake-pool assessment-data) (+ (get current-assessors assessment-data) u1)))
            )
                (begin
                    ;; Update user skill record
                    (map-set user-skills { user: candidate, skill-id: skill-id }
                        {
                            proficiency-level: avg-score,
                            verified: true,
                            last-assessed: (get-current-time),
                            assessment-count: u1,
                            avg-score: avg-score,
                            reputation-points: (+ avg-score u10) ;; Base points plus score
                        }
                    )
                    ;; Update candidate reputation
                    (update-user-reputation candidate (to-int avg-score) true)
                    ;; Return stake plus reward to candidate
                    (try! (as-contract (stx-transfer? reward-per-assessor tx-sender candidate)))
                    (ok avg-score)
                )
            )
            ERR_NOT_FOUND
        )
    )
)

;; Employer verification of skills
(define-public (employer-verify-skill (candidate principal) (skill-id uint) (verified bool) (notes (string-ascii 300)))
    (let (
        (verification-id (var-get next-assessment-id))
    )
        (begin
            (map-set employer-verifications { verification-id: verification-id }
                {
                    employer: tx-sender,
                    candidate: candidate,
                    skill-id: skill-id,
                    verified: verified,
                    verification-date: (get-current-time),
                    notes: notes
                }
            )
            ;; Update user reputation based on employer verification
            (update-user-reputation candidate (if verified 20 -10) verified)
            (var-set next-assessment-id (+ verification-id u1))
            (ok verification-id)
        )
    )
)

;; Read-only Functions

;; Get skill details
(define-read-only (get-skill (skill-id uint))
    (map-get? skills { skill-id: skill-id })
)

;; Get user skill proficiency
(define-read-only (get-user-skill (user principal) (skill-id uint))
    (map-get? user-skills { user: user, skill-id: skill-id })
)

;; Get peer assessment details
(define-read-only (get-peer-assessment (assessment-id uint))
    (map-get? peer-assessments { assessment-id: assessment-id })
)

;; Get user reputation
(define-read-only (get-user-reputation (user principal))
    (map-get? user-reputation { user: user })
)

;; Verify user has required reputation for assessment
(define-read-only (can-assess (user principal))
    (has-sufficient-reputation user)
)

