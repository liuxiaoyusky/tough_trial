# Apple Clock bridge

Install [Tough Trial Clock v1](https://www.icloud.com/shortcuts/d4db234f88654ef8856fa35d1948daaa) once on the target iPhone. The assistant opens it through Apple's Shortcuts x-callback URL mechanism. The shortcut creates an actual Clock alarm, then returns the operation receipt to Tough Trial. It does not read personal files or send input over the network.

The JSON input contains `time` (local `HH:mm`), `title`, and `receipt`. The app validates the next occurrence before launch. Clock alarms have minute precision. A relative request rounds up to the next minute, so five minutes means five to six minutes; the assistant displays the exact time.

`template.plist` was exported from Apple's Shortcuts editor. `generate.py` derives the four-action workflow: read time, read title, Create Alarm, return receipt. The unsigned generated file is source, not an installable release. Sign it with Apple's `shortcuts sign --mode anyone`, import it into Shortcuts, and share the signed workflow through the editor's Copy iCloud Link command. A changed shared workflow requires updating and testing the app's installation URL.

The operation receipt only establishes that Create Alarm completed. It does not prove that the phone played audible sound. Physical acceptance must inspect Clock and obtain the user's actual audible confirmation with iPhone Mirroring closed. See [QA](../../docs/qa/2026-10-25-apple-clock-alarms.md).

Cancellation, error, missing receipt, and interrupted return must not replay the creation automatically. Clock edits and deletion remain in the Clock app; the assistant does not offer an unimplemented undo.

Apple reference: [Use x-callback-url](https://support.apple.com/guide/shortcuts/use-x-callback-url-apdcd7f20a6f/ios).
