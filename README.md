# PVLibrarySnapshot

A small JSON snapshot of an emulator app's library, written by the app into its App Group and
read by its extensions: widgets, Top Shelf, Quick Look, Spotlight and thumbnails. It includes:

- the snapshot model, with recently played, favorites, recently added and every game by id;
- the store, with a load outcome that says why a snapshot is empty;
- `ExtensionTelemetry` signposts and the MetricKit `ExtensionMetricsReport`;
- `PreviewFormatting` helpers.

Provenance, iCube and iFly share this package. The Foundation-only `GameTagText` helper formats tap-to-play metadata and fits whole characters into the space left after the launch URI. Apps own URL routing and NFC sessions.

```swift
.package(url: "https://github.com/Provenance-Emu/PVLibrarySnapshot.git", .upToNextMajor(from: "1.0.0"))
```

The app and each of its extensions build the same configuration:

```swift
let config = LibrarySnapshotConfiguration(
    appGroupIdentifier: "group.com.example.app",
    launchURLScheme: "exampleapp",          // <scheme>://play?id=<game id>
    telemetrySubsystem: "com.example.app"
)
let group = LibrarySnapshotAppGroup(configuration: config)
let store = LibrarySnapshotStore(appGroup: group)
let url = game.launchURL(using: config)
let cover = game.coverURL(in: group)
let telemetry = ExtensionTelemetry(.widget, subsystem: config.telemetrySubsystem)
```

`LibrarySnapshotGame.platform` is a string, so each app keeps its own platform or system type.
Disc and header readers and per-app lookups also stay in the app.

Extracted with history on 2026-10-17 from iCube's `Source/iOS/PVLibrarySnapshot`
(Provenance-Emu/iCube `093cefdccc`). iCube's `DiscHeaderReader`, `LibraryLookup`,
`LibraryPlatform` and `RecentGamesWidgetKind` moved back into iCube.

## Prebuilt XCFramework

A version tag resolves to a prebuilt XCFramework: the tag's `Package.swift` is a
`binaryTarget` pointing at the tag's GitHub Release, so an app that depends on a version
compiles none of this package. `main` and every other branch build from source.

To build a tagged version from source (to step into it in the debugger, say), set
`PV_BUILD_FROM_SOURCE=1` in the environment `xcodebuild` or Xcode starts in, then resolve
packages again.

To release, run **Release XCFramework** from the Actions tab with the new version. Do not
push version tags by hand: such a tag has no binary and builds from source.
[How releases work](https://github.com/Provenance-Emu/.github/blob/main/docs/xcframework-releases.md).

## Ecosystem handoff transport

`EcosystemHandoffStager` and `EcosystemHandoffInbox` share the Foundation-only
transport extracted from public Provenance `PVLibrary` sources
(`Importer/Services/EcosystemIntegration/EcosystemHandoffStager.swift` and
`EcosystemHandoffInbox.swift`). iFly was compared for compatibility. The equivalent iCube transport was
compared for compatibility; iCube's role classification and placement/retry
implementation remain in that host.

The host supplies its existing `<group container>/Ecosystem` URL as `root` and
classifies each `EcosystemHandoffStager.Entry(source:relativePath:role:)` before
calling:

```swift
let manifest = try EcosystemHandoffStager.stage(
    entries: entries, to: peer, from: ownScheme, title: title,
    system: system, md5: md5, root: root
)
let pending = EcosystemHandoffInbox.pending(root: root, own: ownScheme)
EcosystemHandoffStager.collectGarbage(root: root, sender: ownScheme)
```

`stage` also accepts `id` (default UUID), `now` (default current date) and
`fileManager` (default `.default`). Garbage collection accepts `now` and
`fileManager`; discovery accepts `fileManager`. Public `Pending(directory:manifest:)`
lets hosts retain their existing placement APIs. `isSafeRelativePath(_:)` is the
same lexical check used by both apps: no absolute, empty, hidden, dot, traversal,
backslash or NUL path components. It does **not** replace the host's checks for
symlinks while reading or placing files.

The hosts retain layout/deduplication, file roles, sender/recipient capability and
system acceptance, placement, collision handling, retries, routing, UIKit and
App Group entitlement/root selection. Unknown systems and roles pass through;
only v1 `game` manifests addressed to the host are discovered.

### Compatibility and intentional safety changes

- The v1 manifest keys, ISO-8601 date encoding, lowercased recipient/MD5,
  `Handoff/<recipient>/<id>/manifest.json` and `files/<relative path>` are unchanged.
  Source files remain in place. Entries are copied in host-specified order.
- Each attempt writes to its own `.<id>.<UUID>.staging` directory. Only a final
  same-directory rename publishes the complete transfer. Concurrent same-ID
  attempts cannot share intermediate files or remove each other's staging.
  A completed transfer with that ID is preserved and the losing send throws.
- A private `.sender.json` ownership sidecar is written before payload copies
  and removed after the full manifest is atomically written, before publication.
  The published file list, including hidden entries, is unchanged. A valid
  matching manifest proves ownership during the interval before rename.
  No transfer is discoverable until publication.
- Completed transfers expire after **seven days**, based on `manifest.created`,
  and staging after **one hour**, based on directory modification time. The
  comparison remains strictly greater than the threshold. Sender comparison
  remains exact; recipient comparison remains case-insensitive.
- Legacy `.<id>.staging` and new `.<id>.<UUID>.staging` directories without a
  sidecar are collected after one hour **only when**
  their manifest proves the sender, ID and recipient. Legacy staging without
  a readable manifest has no provable owner and is deliberately retained.
  This replaces the old behavior that deleted any sender's old staging.
- Garbage collection skips inconsistent ownership/manifest identities and
  linked directories. Discovery skips directory/manifest ID mismatches and
  symbolic links to transfer directories or manifests. Transport-created
  children of the trusted root must be actual directories; source payloads
  must be regular files. Unsafe identifiers and relative paths are rejected
  before creating a staging directory. The trusted host root is canonicalized
  (for example, `/tmp` becomes `/private/tmp` on macOS).

Each new staging attempt holds an exclusive advisory `flock` on its directory
file descriptor from before ownership/payload writes through final rename and
failure cleanup. The descriptor is opened with `O_DIRECTORY`, `O_NOFOLLOW` and
`O_CLOEXEC`; it does not create a lock file or alter the published tree. Garbage
collection tries the same lock nonblocking before checking sender/age eligibility,
then compares the locked descriptor's device/inode with `lstat` of the pathname
again immediately before removal. An active copy remains protected even when its
directory mtime exceeds one hour, including the marker-free publication interval
and an already renamed directory with an old manifest. Open/locking errors fail
closed. If opening our newly created staging directory fails before ownership
exists, cleanup uses only nonrecursive `rmdir`: populated directories, symlinks
and other attempts are not recursively removed.

The kernel releases the lock on descriptor close or process exit, making stale
abandoned owned attempts reclaimable. Owned legacy staging remains eligible, but
an older sender which does not participate in the advisory protocol cannot gain
active-copy protection retroactively. Darwin and Linux tests re-execute a selected
XCTest case as a separate lock peer, with no runtime compiler or interpreter.
They cover a stale paused copy, the interval before/after rename, normal/abrupt
peer exit, directory substitution and nonrecursive open-failure cleanup.

The App Group is a cooperative app boundary. Hosts must serialize their own
placement/retry operations. Advisory locks coordinate new senders and garbage
collectors; receivers retain their own policy, and the transport does not defend
against a hostile process ignoring locks and swapping paths after the final check.

### Host error mapping

`StageError.noFiles` is retained for an empty classified entry list.
`StageError.unsafePath(String)` and `.invalidIdentifier(String)` identify invalid
host inputs. Copy, directory, manifest-write and publication errors propagate
as filesystem errors. A failure after exclusive staging-directory creation
removes only that attempt's directory; it never removes an existing completed
transfer or another attempt. Hosts with an existing local `StageError` can
preguard empty entries or translate `.noFiles` in their thin adapter. Cleanup
and discovery continue to return a count/list rather than throwing.

`EcosystemHandoffTransportTests` cover disk/wire compatibility, path escape,
unknown wire data, sender/age/identity GC, legacy ownership, symlink boundaries,
failed directory/copy/manifest/marker-removal/rename cleanup, completed-folder collision and
paused concurrent same-ID publication.
