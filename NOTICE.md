# XCross Mobile — source and attribution

XCross Mobile is an independent, modified distribution of SideStore. It is not an
official SideStore or AltStore release, and it is not endorsed by their authors.

The delivery preserves the GNU Affero General Public License version 3 in
`LICENSE`, the original source headers, and upstream attribution resources.
The XCross-specific modifications are supplied under the same AGPL-3.0 terms.
The modified application source, build scripts, and dependency revisions are
included in this delivery. When distributing a binary, distribute its matching
source and the license notices as well.

## Provenance

`upstream.lock.json` records the exact commits used for SideStore, SideSign and
minimuxer, the Swift Package Manager lock, and binary artifact checksums. The
vendored dependency directories contain their source rather than Git submodule
placeholders. A fresh extraction can prepare the dependencies without an
upstream fork, a repository of its own, or submodule setup. The complete iOS
build still requires the user's Apple SDK and device validation.

- SideStore: https://github.com/SideStore/SideStore — AGPL-3.0.
- AltStore, from which SideStore originated: https://github.com/altstoreio/AltStore.
- minimuxer: https://github.com/SideStore/minimuxer — its original license is in
  `Dependencies/minimuxer/LICENSE`.
- SideSign: https://github.com/SideStore/SideSign — original notices are retained.
  The pinned snapshot does not contain a standalone LICENSE file; this notice
  does not invent or expand a license grant for that dependency.

Other Swift packages and binary frameworks retain their respective upstream
licenses. Their exact sources and revisions are recorded in the project
`Package.resolved` and `upstream.lock.json`; the main app license does not replace
the dependencies' notices.

## Build identity

The application is displayed as **XCross Mobile** and uses base bundle identifier
`com.xcross.mobile`. Version 0.2.0 uses the local SwiftPM product and executable
`XCrossMobile`, with new SwiftUI sources in `Mobile/Sources`. The earlier Xcode
tree, whose target and executable were `SideStore`, is retained separately for
provenance and is not compiled by this local target. The installation tool
provisions and signs the app for the user's own account and device.

This package is intended for implementation and device testing. Compilation
alone cannot establish whether Apple authentication, local VPN communication,
or renewal works on a particular iPhone. The local build does not upload the
project or use a remote CI service.
