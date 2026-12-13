# Capture reading and personal development builds

User approved the reading/editor design on 2026-11-17. The source text and media
remain the durable record; rendered Markdown is never persisted.

## Delivered behavior

- Capture history shows a title, date and two-line summary. Existing entries and
  newly imported records open in a separate reader.
- Native Markdown blocks cover headings, inline styling, nested lists, quotes,
  code and tables. Tables and code can scroll horizontally. No remote images or
  executable HTML are loaded by the renderer.
- Body text defaults to 18 pt, with 16/18/22 choices and iOS Dynamic Type. Mac
  reading width is bounded. Capture input, import previews and note cards also
  use larger text.
- Editing uses an independent draft. Preview and Cancel do not save; Save uses
  the original revision and retains media blocks. Conflict errors retain the
  draft and offer copying it before reopening the newer record.
- Personal builds default to full Debug. The shared settings page identifies
  the development build. App Store feature pruning is an explicit separate path.

## Verified

Final unified acceptance: **8 tests passed** — 3 app/store tests and 5 UI tests,
run `exec_02032a017d58bf488d9d85cd`, Workbench verification passed.

The UI tests actually open More → Capture → a record, change font size, edit,
preview, cancel, save/reopen, reject whitespace-only drafts, and import/open a
saved record. Data tests verify no-op revision behavior, retained attachment
bytes and text-block identity, and stale-revision rejection without overwriting
another composer. Tests use synthetic in-memory entries and temporary assets.

The initial test navigation used an obsolete tab-bar query. The first app launch
also reused an existing test process without the new fixture environment.
Tests now use the current navigation and explicitly terminate before launch.
The failed runs and a project-resolution timeout remain in local evidence.

Markdown structure checks, ToughTrialV2Checks, FocusTimelineCoreChecks and
`swift build` passed (`exec_6f155910d7dc7b9c8f1a0648`). Final native Mac Debug
compilation passed (`exec_6db4b2fee03c83b322f4b5fc`, verification passed).
iPhone Debug 54 built with Apple Development signing and `get-task-allow=true`.

## Device status

| Device | Actual result |
| --- | --- |
| iPhone 13 Pro | Build 51 → full Debug 54 installed in place; launch succeeded (`exec_ce424a50cce5b6a1133aee1f`). Post-install read found 213 tasks and 1 note (`exec_a6bf4aae0f8f3dd2fe9fc50f`). |
| Local Mac | Build 51 → full Debug 54 installed and launched, using Apple Development from the same team. Unsandboxed data location retained (`exec_04534996473e44fdc7ee46c6`). |
| Mac mini | Build 53 → full Debug 54 installed and launched with the same Apple Development identity. Existing sandbox retained (`exec_abb5ad3495070a9305be3bdf`). |

The initial Developer ID attempt was blocked by the old dedicated release
keychain (`SecKeychainUnlock -25293`). The owner could not find that password.
Personal updates instead used the already available Apple Development identity
from the same team; this signing/build passed (`exec_be67568e4ede11f10ec7b765`).
No keychain was reset, no credentials were exported, and no quarantine or system
protection was removed. Future personal updates follow
`Tools/PersonalDevelopment/README.md`.

Both Mac installations kept rollback apps and complete local data backups. The
snapshot was byte-identical through bundle replacement. Post-launch verification
found all prior task IDs, 319 tasks on each Mac, unchanged capture state and
identical attachment bytes. Mac mini retained the owner's 2 imported records
and 2 assets. Existing GitHub locations/automatic-sync settings were unchanged,
and both apps successfully synced after their update with no recorded failure
or conflict (`exec_1c2607027ca584f903d44883`). Background retry/in-progress flags
can still indicate queued work; this does not claim every later edit is synced.

## Remaining acceptance

Actual Mac window interactions remain unverified: Screen Sharing and local app
AX calls timed out, including after updating. The owner's imported notes were
verified only through local preservation checks, not visual inspection. Phone
installation/launch and data presence are verified; UI interaction evidence is
from the iPhone 17 Pro simulator, not the physical phone. The reader's More →
Organize/attachments action, conflict-copy button, attachment previews/sharing
and system Dynamic Type settings were not re-exercised in this test batch.

The workspace contains pre-existing unrelated changes. They were preserved;
there is no clean-workspace/commit closeout claim. No App Store or TestFlight
upload was performed. Private logs, snapshots and screenshots stay in ignored
local runtime directories; no personal journal content was copied into this QA.
