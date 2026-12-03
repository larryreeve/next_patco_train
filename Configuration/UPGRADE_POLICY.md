# Required upgrades

Publish root-level `upgrade-policy.json` alongside `privacy.md` and `support.md` on the public `main` branch of this repository.
The app reads:
https://raw.githubusercontent.com/larryreeve/next_patco_train/main/upgrade-policy.json

Both channels start with enforcement disabled. For the intended channel only:

1. Ensure the replacement build is available to all affected testers or App Store users.
2. Set `minimumSupportedVersion` to the release version (CFBundleShortVersionString, e.g. `1.3`) and `minimumSupportedBuild` to its integer CFBundleVersion (e.g. `20`). Versions compare numerically first, with omitted components treated as zero. Builds compare only within the same version: `1.3 (19)` is blocked, `1.3 (20)` is allowed, `1.4 (1)` is allowed, and `1.2 (99)` is blocked.
3. Set `enforcementEnabled` to `true`, adjust the message, and publish to main.
4. To undo enforcement, set `enforcementEnabled` to `false` and publish again.

Keep schemaVersion at 2. GitHub/CDN caching can delay changes. The app checks on
launch, foreground entry, and Check Again. It does not persist blocking policies;
network failures, non-200 responses, malformed JSON, and unsupported schemas fail
open. This is an update prompt mechanism, not an offline security boundary.

App Store and TestFlight rules are separate. A sandbox App Store receipt selects
the TestFlight rule. Active journey sessions defer the screen until tracking ends
or expires. Widgets are not blocked. Existing builds without this feature cannot
be forced to upgrade. Publishing this file does not publish a new app build.
