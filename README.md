# ATTA AI IPTV for iPhone and iPad

This repository contains the iOS player, build scripts and local tests for version 1.1.0. It includes no channel subscription. Supply your own authorized media.

## Build

Use Xcode 26 with XcodeGen 2.42 or later. In a fresh checkout run `bash ios/Tools/verify-input.sh` once. The script verifies an existing public release archive and restores only the public verification data used to validate signed licenses. Then run `bash ios/Tools/validate.sh` to build the unsigned app and run simulator tests. For the local StoreKit suite use a fresh checkout with the iOS 18.5 simulator and set `ATTA_STORE_ONLY=1`.

The build uses the pinned Google Cast SDK and fetches its resources from Google. Apple distribution signing and App Store delivery are handled separately. Public CI has no access to publisher credentials or ATTA member data.

© 2026 ATTA PRODUCT LABS LLC. All rights reserved. Third-party names, logos, code and media remain subject to their respective terms.
