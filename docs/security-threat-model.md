# Security threat model and privacy baseline

Status: initial provider-independent baseline, reviewed against the repository state on 13 December 2026. This document is not a penetration-test report and does not approve production bank, card or UPI connectivity.

## Scope and security objectives

The current application supports manual expenses, family finance features, statement imports, transaction review and explainable insights. Automatic financial-data providers remain unconfigured.

The baseline must:

- prevent one user from reading or changing another user's finance data;
- keep authentication tokens, service-role credentials, statement passwords and retained originals private;
- prevent unreviewed automation from silently changing financial classifications;
- make imports, corrections, lifecycle changes and deletions attributable and recoverable where designed;
- return sanitized errors and privacy-safe operational telemetry.

## Protected assets

| Asset | Sensitivity | Primary protection |
| --- | --- | --- |
| Supabase access and refresh tokens | Critical | Browser storage boundary, TLS, short validity, server JWT validation |
| Supabase service-role key | Critical | Backend encrypted environment only; automated tracked-source scan |
| Transactions, expenses and family membership | High | Owner/family authorization plus PostgreSQL RLS and scoped RPCs |
| Uploaded statements and OCR text | High | In-memory parsing by default; private, time-limited retention only by opt-in |
| Statement passwords | Critical | HTTPS transport and in-memory use; never persisted or logged |
| Audit events and import fingerprints | Medium | Append-only application flow, owner scope and database constraints |
| Masked account/card identifiers | Medium | Masked-only input and output; no PAN, PIN, OTP or bank credentials |

## Trust boundaries and data flow

1. The browser loads the Angular application from Vercel. Browser security headers restrict executable, network and framing origins.
2. The browser authenticates with Supabase Auth and sends a bearer JWT to the Render API.
3. The API validates issuer, audience, lifetime and signature metadata before forwarding the same user JWT to Supabase REST.
4. PostgreSQL RLS and security-definer RPC ownership checks enforce tenant isolation independently of UI controls.
5. Statement files cross the browser/API boundary over HTTPS. Parsing and OCR run inside the API container; originals are not retained unless the user explicitly opts in.
6. The API can use the service-role key only for narrowly scoped server operations such as final account deletion. The key must never enter Angular, logs, database rows or repository files.

## Threats and controls

| Threat | Example | Current controls | Residual action |
| --- | --- | --- | --- |
| Broken object authorization | Changing a transaction ID to access another user | JWT authentication, owner-scoped RPCs, RLS, tenant-isolation pgTAP tests | Repeat authorization review for every new RPC |
| Token theft or replay | Stolen browser JWT used against the API | HTTPS, exact issuer/audience/lifetime validation, zero clock skew, no token logging | Evaluate shorter sessions and device revocation before provider pilot |
| Cross-origin abuse | Untrusted site calls authenticated API endpoints | Explicit production/local CORS allowlist; no credentialed wildcard CORS | Keep Render `Cors__AllowedOrigins` synchronized with approved deployments |
| Browser injection | Compromised script exfiltrates finance data | CSP without inline/eval scripts, CSP-compatible stylesheet loading, framing denial, restricted connect origins and Angular escaping | Remove `unsafe-inline` styles when UI styling permits nonce/hash enforcement |
| Sensitive response caching | Shared browser/proxy stores API data | API `Cache-Control: no-store` and `Pragma: no-cache` | Verify CDN configuration during hosting changes |
| Secret disclosure | Service-role key committed or bundled | CI JWT decoding and credential-pattern scan; backend-only configuration | Add managed secret rotation exercise |
| Malicious statement | Oversized, malformed or adversarial PDF | Size/type validation, isolated parser/OCR process dependencies, sanitized errors | Fuzz parsers and set container CPU/memory limits |
| Import replay/duplication | Same rows imported repeatedly | Checksums, fingerprints, idempotency constraints and duplicate reporting | Extend fixtures as institutions change formats |
| Unsafe automation | Stale suggestion applies a category not reviewed | Explicit acceptance, expected-category binding, evidence thresholds and audit | Preserve manual override precedence |
| Log injection/data leakage | Narration or exception secrets enter logs | Correlation-ID validation, structured logging and sanitized exception responses | Add centralized log-field allowlist before provider pilot |
| Destructive account action | Accidental or hostile deletion | Exact confirmation phrase, family-head preflight, server-only deletion authority | Test backup/restore and deletion runbooks |
| Supply-chain compromise | Vulnerable or replaced package/action | Lockfiles, pinned Playwright/CLI versions, commit-pinned third-party setup action and isolated CI builds | Add dependency review and scheduled vulnerability triage |

## Privacy review

- Data minimization: only transaction fields needed for ledger and reconciliation are stored.
- Purpose limitation: history-derived insights use only the authenticated owner's confirmed records.
- User control: retention is off by default; suggestions and matches require explicit action; export and deletion are available.
- Isolation: family sharing is explicit and does not make imported owner transactions globally visible.
- Logging: tokens, full statements, passwords, service-role credentials and raw sensitive payloads are prohibited.
- External processing: OCR is local to the API container. No external AI service receives transaction or statement data.

## Verification and release gates

Every pull request runs backend tests, Angular tests, Playwright acceptance tests, a disposable Supabase migration/RLS suite, and the tracked-source security baseline. Production smoke checks remain unauthenticated and never read finance data.

Before enabling any real provider, complete an independent penetration test covering authorization, JWT handling, webhook signatures/replay, SSRF, parser abuse, rate limiting and deletion. Record findings and remediation against the exact provider scopes and deployed commit.

## Incident and recovery priorities

1. Revoke exposed credentials and sessions; disable affected provider/webhook surfaces.
2. Preserve privacy-safe audit and platform logs without copying statement content.
3. Determine affected users, rows, time window and authorization path.
4. Restore from a verified backup only after isolating the cause and validating RLS/migrations.
5. Notify affected users and authorities when applicable, then document corrective tests.

Backup/restore automation and a timed disaster-recovery exercise are the next hardening milestone.
