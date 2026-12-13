# Personal development installations

The owner's Mac, Mac mini and iPhone use the full application in **Debug**.
Install each verified V2 app update on all three as part of delivery. Record
the installed build and launch result for each, including any outstanding
installation or launch check on an offline or locked device.
Do not use `TOUGH_TRIAL_APP_STORE`, the stable-release worktree, TestFlight,
or the public release preparation scripts for personal updates.

Generate the root project with `xcodegen generate`. Build with the Debug
configuration, a new `CURRENT_PROJECT_VERSION`, and no App Store compilation
condition. Keep the existing bundle IDs and signing team. iPhone uses Apple
Development signing and Xcode/device installation in place, without uninstalling.
The settings screen shows `开发版` and the actual build number.

Mac signing and the data location are independent of the Debug configuration.
Use an existing Apple Development identity from the same team for personal
builds; personal updates do not require the separate public-release keychain.
Preserve the prior signed app for rollback and verify existing account access
after a signing-identity change. Do not export saved credentials, reset a
keychain, or weaken system protections to make an update work.

- The local Mac's existing installation has no sandbox. Preserve this storage
  setting and its Application Support directory.
- Mac mini's existing installation has a sandbox. Use `ENABLE_APP_SANDBOX=YES` and
  `CODE_SIGN_ENTITLEMENTS=Sources/ToughTrialMacApp/ToughTrialMac.entitlements`
  for that build (or sign the same Debug product with those entitlements).
- Do not switch an existing host between these storage modes as part of an
  ordinary update. If both directories exist, never merge or overwrite them
  based only on a timestamp or a file count.

Before replacing an app, verify its bundle, signature and data location, quit
gracefully, and preserve a local rollback copy. After installation, verify the
installed build, development label, full feature scope and preserved data.
Build success alone does not demonstrate installation or UI acceptance.
