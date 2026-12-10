# Roadmap

## ENVAX Pay product-scope freeze — 2026-12-08

The product scope is frozen for implementation: the 24 previously agreed modules plus the additional capabilities below are the target, not a claim of completion. Prioritize coding, integration, security checks, and evidence; do not add new product features without an explicit scope-change decision. Every row below remains **NOT IMPLEMENTED** unless repository code and tests prove otherwise. Mock figures in the proposed owner dashboard are design-only and must never appear as production data.

### Additional frozen capabilities (proposed, not implemented)

| Capability | Initial implementation boundary |
|---|---|
| Financial assistant | Natural-language queries over authorized, deterministic SQL/report tools; no paid AI dependency and no invented balances. |
| Exception inbox | Surface only items needing human review, with provenance and actionable resolution. |
| Rules / automation center | User-configured classification, reminders, announcements, missing-invoice detection and approval thresholds; preview, audit, pause and safe retry controls. |
| Money requests / remote approvals | Employee justification, scoped approver permissions, explicit decisions and audit history. |
| Payment links | Share payment instructions/references only; do not initiate or process funds. |
| Document inbox | Collect and organize invoices, receipts and supporting evidence with private access controls. |
| Financial calculator / calendar | Calculate discounts, installments, interest and payment allocation; show due dates and commitments. Calculations are advisory until explicitly recorded. |
| Cost centers / shared expenses | Attribute and distribute expenses across people, businesses or departments without duplicating the underlying movement. |
| Accountability / cash advances | Track employee custody, due dates, evidence and settlements; distinguish an advance from a completed expense. |
| Auditor mode | Read-only visibility into records, provenance and history; no mutation privileges. |
| Bulk reconciliation | Batch matching with per-item provenance, confidence, exceptions and human review; no unverified automatic bank confirmation. |
| Android widgets / shortcuts | Show authorized summary and open quick capture flows; protect sensitive amounts and require device authorization. |
| Diagnostics center | Check connectivity, permissions, notification receivers and sync without transmitting private notification content by default. |
| UX preferences | Light/dark themes, biometric local lock, quick amount concealment, global search, favorites, frequent contacts, templates, voice commands, camera capture, safe undo for unposted drafts, accessibility/text sizing and guided setup. |
| Local and connected modes | Local use without registration; optional connected mode for business and multiple devices, with explicit sync/privacy state. |
| Owner control center | Real-data treasury overview and exception counts; never seed production with the illustrative amounts from the proposal. |

### Explicitly out of scope for this freeze

- Direct execution of bank transfers, custody of money, issuing cards, investments, full tax accounting, and building a payment processor.
- Paid AI, paid bank APIs or other required paid services. Integrations that need credentials, contracts or money movement remain disabled until separately approved and safely designed.

### Delivery rule

Scope freeze is not a release gate waiver. Each capability stays pending until implementation, tests, authorization boundaries and operational limits are verified. Continue with dependency-ordered vertical slices; preserve the existing zero-cost, no Actions, no Google Play, and no production-data fabrication restrictions.

## Milestone 0 - Research / compliance
- [x] Choose reference projects from public READMEs.
- [ ] Clone, audit LICENSE and sources, run upstream tests on developer machine.
- [ ] Confirm real notification payloads in Colombia using anonymized samples.

## Milestone 1 - Android-only MVP
- [ ] NotificationListenerService and explicit onboarding.
- [ ] Provider-specific parser fixtures, debit/credit classifier, dedupe.
- [ ] Offline Room history; TTS; display merchant's issued Bre-B QR.
- [ ] Tests: false positive rate, missing notifications, latency, device reboots.

## Milestone 2 - Rust sync backend (repositorio privado)
- [ ] Authenticated device registration, HTTPS only, revocable credentials.
- [ ] PostgreSQL multi-tenant event store, audit log, idempotency keys.
- [ ] Background sync, report reconciliation states without claiming bank verification.

## Milestone 3 - Official confirmations
- [ ] Select contracted provider with sandbox and documented signatures.
- [ ] Provider adapters, signed webhooks, reference matching, retries/reversals.
- [ ] Preserve source provenance; never upgrade Android observation without official evidence.
