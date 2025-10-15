;; Credential Issuance System
;; Issue tamper-proof educational certificates, verify learning achievements, manage institution accreditation,
;; handle credential transfers, and maintain academic integrity

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_UNAUTHORIZED (err u401))
(define-constant ERR_NOT_FOUND (err u404))
(define-constant ERR_ALREADY_EXISTS (err u409))
(define-constant ERR_INVALID_INPUT (err u400))
(define-constant ERR_EXPIRED (err u410))
(define-constant ERR_REVOKED (err u411))

;; Data Variables
(define-data-var next-credential-id uint u1)
(define-data-var next-institution-id uint u1)
(define-data-var contract-paused bool false)

;; Data Maps
(define-map institutions
    { institution-id: uint }
    {
        name: (string-ascii 100),
        authorized: bool,
        accreditation-level: uint,
        created-at: uint,
        credentials-issued: uint
    }
)

(define-map credentials
    { credential-id: uint }
    {
        institution-id: uint,
        recipient: principal,
        credential-type: (string-ascii 50),
        program-name: (string-ascii 100),
        completion-date: uint,
        expiration-date: (optional uint),
        grade: (optional (string-ascii 10)),
        metadata-uri: (string-ascii 200),
        issued-at: uint,
        revoked: bool,
        transferable: bool
    }
)

(define-map credential-owners
    { credential-id: uint }
    { owner: principal }
)

(define-map institution-admins
    { institution-id: uint, admin: principal }
    { authorized: bool }
)

(define-map recipient-credentials
    { recipient: principal, credential-id: uint }
    { active: bool }
)

(define-map credential-templates
    { template-id: uint }
    {
        name: (string-ascii 100),
        required-fields: (list 10 (string-ascii 50)),
        validity-period: (optional uint),
        transferable: bool,
        institution-id: uint
    }
)

;; Private Functions
(define-private (is-contract-owner (user principal))
    (is-eq user CONTRACT_OWNER)
)

(define-private (is-institution-admin (institution-id uint) (user principal))
    (default-to false 
        (get authorized 
            (map-get? institution-admins { institution-id: institution-id, admin: user })
        )
    )
)

(define-private (is-institution-authorized (institution-id uint))
    (default-to false 
        (get authorized 
            (map-get? institutions { institution-id: institution-id })
        )
    )
)

(define-private (credential-exists (credential-id uint))
    (is-some (map-get? credentials { credential-id: credential-id }))
)

(define-private (get-current-time)
    stacks-block-height ;; Using stacks-block-height as time proxy
)

;; Public Functions

;; Register a new educational institution
(define-public (register-institution (name (string-ascii 100)) (accreditation-level uint))
    (let (
        (institution-id (var-get next-institution-id))
        (current-time (get-current-time))
    )
        (if (is-contract-owner tx-sender)
            (begin
                (map-set institutions
                    { institution-id: institution-id }
                    {
                        name: name,
                        authorized: true,
                        accreditation-level: accreditation-level,
                        created-at: current-time,
                        credentials-issued: u0
                    }
                )
                (map-set institution-admins
                    { institution-id: institution-id, admin: tx-sender }
                    { authorized: true }
                )
                (var-set next-institution-id (+ institution-id u1))
                (ok institution-id)
            )
            ERR_UNAUTHORIZED
        )
    )
)

;; Add admin to an institution
(define-public (add-institution-admin (institution-id uint) (admin principal))
    (if (or (is-contract-owner tx-sender) (is-institution-admin institution-id tx-sender))
        (begin
            (map-set institution-admins
                { institution-id: institution-id, admin: admin }
                { authorized: true }
            )
            (ok true)
        )
        ERR_UNAUTHORIZED
    )
)

;; Issue a new credential
(define-public (issue-credential 
    (institution-id uint)
    (recipient principal)
    (credential-type (string-ascii 50))
    (program-name (string-ascii 100))
    (completion-date uint)
    (expiration-date (optional uint))
    (grade (optional (string-ascii 10)))
    (metadata-uri (string-ascii 200))
    (transferable bool)
)
    (let (
        (credential-id (var-get next-credential-id))
        (current-time (get-current-time))
        (institution (map-get? institutions { institution-id: institution-id }))
    )
        (if (and 
            (is-institution-admin institution-id tx-sender)
            (is-institution-authorized institution-id)
            (is-some institution)
            (not (var-get contract-paused))
        )
            (begin
                (map-set credentials
                    { credential-id: credential-id }
                    {
                        institution-id: institution-id,
                        recipient: recipient,
                        credential-type: credential-type,
                        program-name: program-name,
                        completion-date: completion-date,
                        expiration-date: expiration-date,
                        grade: grade,
                        metadata-uri: metadata-uri,
                        issued-at: current-time,
                        revoked: false,
                        transferable: transferable
                    }
                )
                (map-set credential-owners
                    { credential-id: credential-id }
                    { owner: recipient }
                )
                (map-set recipient-credentials
                    { recipient: recipient, credential-id: credential-id }
                    { active: true }
                )
                ;; Update institution stats
                (map-set institutions
                    { institution-id: institution-id }
                    (merge (unwrap-panic institution)
                        { credentials-issued: (+ (get credentials-issued (unwrap-panic institution)) u1) }
                    )
                )
                (var-set next-credential-id (+ credential-id u1))
                (ok credential-id)
            )
            ERR_UNAUTHORIZED
        )
    )
)

;; Transfer credential ownership
(define-public (transfer-credential (credential-id uint) (new-owner principal))
    (let (
        (credential (map-get? credentials { credential-id: credential-id }))
        (current-owner-data (map-get? credential-owners { credential-id: credential-id }))
    )
        (if (and
            (is-some credential)
            (is-some current-owner-data)
            (is-eq tx-sender (get owner (unwrap-panic current-owner-data)))
            (get transferable (unwrap-panic credential))
            (not (get revoked (unwrap-panic credential)))
        )
            (begin
                (map-set credential-owners
                    { credential-id: credential-id }
                    { owner: new-owner }
                )
                (map-delete recipient-credentials
                    { recipient: tx-sender, credential-id: credential-id }
                )
                (map-set recipient-credentials
                    { recipient: new-owner, credential-id: credential-id }
                    { active: true }
                )
                (ok true)
            )
            ERR_UNAUTHORIZED
        )
    )
)

;; Revoke a credential
(define-public (revoke-credential (credential-id uint) (reason (string-ascii 200)))
    (let (
        (credential (map-get? credentials { credential-id: credential-id }))
    )
        (if (and
            (is-some credential)
            (is-institution-admin (get institution-id (unwrap-panic credential)) tx-sender)
            (not (get revoked (unwrap-panic credential)))
        )
            (begin
                (map-set credentials
                    { credential-id: credential-id }
                    (merge (unwrap-panic credential) { revoked: true })
                )
                ;; Deactivate in recipient mapping
                (map-set recipient-credentials
                    { recipient: (get recipient (unwrap-panic credential)), credential-id: credential-id }
                    { active: false }
                )
                (ok true)
            )
            ERR_UNAUTHORIZED
        )
    )
)

;; Read-only Functions

;; Get credential details
(define-read-only (get-credential (credential-id uint))
    (map-get? credentials { credential-id: credential-id })
)

;; Get institution details
(define-read-only (get-institution (institution-id uint))
    (map-get? institutions { institution-id: institution-id })
)

;; Verify credential authenticity
(define-read-only (verify-credential (credential-id uint))
    (let (
        (credential (map-get? credentials { credential-id: credential-id }))
    )
        (if (is-some credential)
            (let (
                (cred-data (unwrap-panic credential))
                (current-time (get-current-time))
                (is-expired (match (get expiration-date cred-data)
                    exp-date (> current-time exp-date)
                    false
                ))
            )
                (ok {
                    valid: (and (not (get revoked cred-data)) (not is-expired)),
                    revoked: (get revoked cred-data),
                    expired: is-expired,
                    institution-authorized: (is-institution-authorized (get institution-id cred-data))
                })
            )
            ERR_NOT_FOUND
        )
    )
)

;; Get credential owner
(define-read-only (get-credential-owner (credential-id uint))
    (map-get? credential-owners { credential-id: credential-id })
)

;; Check if user is institution admin
(define-read-only (is-admin (institution-id uint) (user principal))
    (is-institution-admin institution-id user)
)

