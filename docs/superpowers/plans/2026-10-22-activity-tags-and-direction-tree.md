# Activity tags, single timer and direction tree implementation

Goal: Let the user classify all tasks, see actual daily time shares, execute one task at a time and grow the approved direction tree on iOS and Mac.
Architecture: Shared V2Engine transactions and versioned snapshot/schedule data; dedicated structured AI client using existing settings; shared SwiftUI presentation.
Tech stack: Swift / SwiftUI / XCTest / GitHub Markdown sync.
Spec: docs/superpowers/specs/2026-10-22-activity-tags-and-direction-tree-design.md
Authorization: User approved “同意，update feature map并执行吧”.
Global constraints: Preserve dirty baseline and personal data. Release is authorized by the continuing Mac/TestFlight delivery request; the user requested a fresh retest on 2026-10-22. Do not rewrite historical timing. Old clients must reject new sync format. Classifications never alter task kind or parent.
Review focus: Atomic timer changes; stale AI and manual edits; snapshot/Markdown compatibility; real UI controls and honest evidence.

## Tasks
1. Register four Feature Map entries as in progress. Preserve stale evidence in unrelated entries.
2. Add single-active regression tests in Tests/ToughTrialWorkspaceTests. Update V2Engine start/resume/complete and old parallel engine check expectations. Verify idempotence, failure rollback, same timestamp, pause/finish no automatic start; surface legacy/offline overlaps for explicit resolution.
3. Implement V2ActivityTag models and commands, default 14 tags, snapshot v4, schedule v3, three-way catalog/assignment merge and import/restore. Verify old schema migration, archived tasks, manual protection, stale results, safe undo and round trips.
4. Add V2ActivityTagClient using existing configuration and transport; strict typed response with match/suggestion/insufficient. Add daily clipped-duration report and reusable direction skeleton command. Verify invalid output, time boundaries, pending bucket, overlap flag and tree non-overwrite.
5. Add shared store classification queue and task label editing/management, full reclassification cancel/resume/undo, task filters, recall time report and direction creation entry. Both Mac and iOS use shared domain and configured AI.
6. Run recorded package checks/tests and both native builds. Exercise available UI primary/cancel/undo/empty paths; document remaining device/live-AI gaps. Update Feature Map with actual evidence, never count design or compile alone as product acceptance.

## Verification
Use existing shared AI Dev Workbench state. Pin relevant source SHA256 in bounded execution requests; persist command logs locally; verify each run, inspect workspace per stage, close out against actual run. Preserve dirty/unrelated work as open closeout items.

## Stage result (2026-10-22)

Steps 1–5 implemented. Step 6: package tests (386, six skipped), active/compatibility checks, package build, Mac native build/model tests passed. Mac tag UI and iPhone simulator tag/tree/single-timer interactions passed. Time-report UI changed date and displayed the fixture's actual 45 minutes; the empty-date retry lost CoreSimulator service and has no terminal execution record. Preserve that unresolved run; do not rerun to replace its evidence. Full human, real-AI and cross-device acceptance remain open. No production data reclassification or release performed. QA contains the control inventory and exact run IDs.

## Authorized retest and release continuation

New iOS run completed all four scenarios, 4 passed / 0 failed. Its request-generator hash changed during execution; the unchanged app/test inputs and original xcresult were independently checked in exec_f566f48735b08a6422493cc6. Preserve both the source-change warning and the earlier unresolved run. Release Build 35 uses a frozen 377-file build-input manifest and the configured noninteractive signing/upload flow. See QA for actual publication status.
