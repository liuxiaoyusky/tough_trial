# Tough Trial

Tough Trial is a native SwiftUI iPhone app with a native Mac client. Its five
core surfaces are `今天` (today's execution), `任务` (task structure and future
work), `助手` (general AI assistance and planning), `回想` (reflection grounded
in execution records), and `随手记` (text, dictation, media, ledger and notes).
Other modules remain independently available; they are not additional task
types.

## Start Here

For current product behavior, read [`docs/spec.md`](docs/spec.md). It states the
current contract and links to detailed and historical specs. Use
[`docs/feature-map.json`](docs/feature-map.json) to find feature-to-code and
test mappings, and [`docs/roadmap.md`](docs/roadmap.md) for current priorities
and delivery state. Read the relevant QA record before changing a feature,
then trace the implementation and tests.
The repository's [`CLAUDE.md`](CLAUDE.md) is the shared agent guide;
[`AGENTS.md`](AGENTS.md) is its symlink.

The task workspace has four views: list, structure, time, and fishbone. The
growth tree is part of structure. At most one task timer runs at a time;
switching tasks pauses the previous execution atomically and preserves elapsed
time. Task titles and optional body text share a continuous document editor;
task identity, hierarchy, schedule, and execution history have separate domain
rules documented in the current spec.

Local storage is the primary source of business data. Task/schedule sync and
Capture source-record sync are separate GitHub channels with independent state.
In Capture sync, derived notes, ledger data, AI results, and credentials remain
local. A sync design or passing automated checks do not by themselves establish
device installation or interaction acceptance; use the linked QA records for
those statuses.

## Repository Map

- `Sources/ToughTrialV2Core/`: shared task, execution, planning, sync, and domain
  rules.
- `Sources/ToughTrialAppShared/`: shared task draft, save, and undo service for
  iPhone and Mac.
- `Sources/ToughTrialV2App/`: iPhone SwiftUI app and shared views.
- `Sources/ToughTrialMacApp/`: native Mac app and platform-specific adapters.
- `Sources/FocusTimelineCore/`: compatibility domain.
- `Tests/`, `Checks/`, and `docs/qa/`: automated checks, integration/UI tests,
  and recorded acceptance evidence.
- `docs/superpowers/specs/`: detailed designs and dated decision history.

## Development Builds

The owner's personal Mac, Mac mini, and iPhone use full-feature Debug builds.
Do not set `TOUGH_TRIAL_APP_STORE` or use the public-release preparation path
for personal installs. Preserve bundle identifiers, data containers, and
keychain access; back up before replacing an app, and do not uninstall or reset
data to switch channels. App Store or TestFlight publication is a separate,
explicit task. A successful build does not establish installation or user
acceptance.

## Requirements

- macOS with Xcode 26 or newer
- iOS 17 deployment target
- Swift 6
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## Useful Commands

Run commands through the recorded `ai-dev-workbench` execution workflow in
[`CLAUDE.md`](CLAUDE.md), then verify the returned execution ID. Choose the
checks relevant to the changed area:

```bash
swift run ToughTrialV2Checks
swift run FocusTimelineCoreChecks
swift test --filter ToughTrialWorkspaceTests
swift test --filter ToughTrialCaptureTests
swift test --filter ToughTrialScheduleLiveTests
swift build
```

For Xcode project changes, regenerate with `xcodegen generate`. An unsigned
iOS Simulator build can use:

```bash
xcodebuild \
  -project ToughTrial.xcodeproj \
  -scheme ToughTrial \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO \
  build
```

For UI changes, follow the project guide's interaction acceptance rules and
relevant iOS or Mac UI QA: exercise visible controls, verify resulting state,
and record cancel, undo, and empty/disabled paths where applicable. Do not
describe a screenshot or build as interaction acceptance.

## Privacy And License

Business data is stored locally first. Remote AI work uses the locally
configured provider and the data needed for the requested operation; inspect
the relevant feature spec for disclosure and data-scope rules. Never commit
credentials, personal task snapshots, private workspace exports, or machine-
specific runtime data.

Copyright 2026 Tough Trial contributors. Except where otherwise noted, original
source code and documentation are licensed under the
[Apache License, Version 2.0](LICENSE). Third-party code and materials retain
their respective licenses and notices.
