# NFD2NFC

A native macOS app and Terminal command that convert file and folder names to
Unicode NFC. Useful when sharing Korean filenames with Windows users. Works with
other canonically decomposed Unicode names, too. File contents are never edited.

## Build and open

Requires macOS 13 or later and Apple's Xcode Command Line Tools (Swift 5.9+).
There are no third-party dependencies. If needed, install the tools with
`xcode-select --install`.

```sh
./scripts/build.sh
open dist/NFD2NFC.app
```

The build produces:

- `dist/NFD2NFC.app` — the native app. You can copy it to Applications.
- `dist/NFD2NFC.zip` — the app bundle packaged for sharing.
- `dist/nfd2nfc` — the standalone Terminal command.

The binaries target the Mac's build architecture. The app is locally ad-hoc signed;
distribution to other Macs would require appropriate signing and notarization.

The app icon uses the existing blue palette, a white Korean **한**, and a mint
check mark. It includes native icon sizes from 16 to 1024 pixels, with a simplified
mark at 16 points. The checked-in icon is bundled automatically during builds.
To edit and regenerate its vector artwork:

```sh
# Edit scripts/generate-icon.swift, then:
./scripts/generate-icon.sh
./scripts/build.sh
```

## macOS app

1. Choose or drop one or more files/folders, or paste a path and click **Preview Path**.
2. Review the proposed filenames. **Include subfolders** is on by default.
3. Click **Convert to NFC**. The app verifies each stored name and reports results.

**Choose…** also accepts multiple selections. ⌘O opens the picker. You can drag
files onto the app icon in Finder. Scan errors and name collisions are displayed;
other eligible entries can still be converted.

NFD and NFC often look identical on macOS. The preview shows the resulting name
and its UTF-8 byte count so you can see the normalization change. All scanned
files and folders are visible: names needing conversion are highlighted, and
names already in NFC appear in grayscale with an **NFC · No change** label.
These gray entries are never added to the conversion queue and remain visible
in the results. If all names are already NFC, the list stays visible and
**Convert to NFC** is disabled.

## Terminal

Preview a folder without modifying it:

```sh
./dist/nfd2nfc --dry-run "$HOME/Documents/Shared"
```

Convert all filenames and folder names inside it, including the selected folder:

```sh
./dist/nfd2nfc "$HOME/Documents/Shared"
```

Convert a single file, or several files/folders:

```sh
./dist/nfd2nfc "/path/to/한글 문서.pdf"
./dist/nfd2nfc "/path/to/자료" "/path/to/another file.txt"
```

To rename only a selected folder and its immediate children:

```sh
./dist/nfd2nfc --shallow "/path/to/자료"
```

Use `--` before paths beginning with `-`. Quote paths containing spaces.
`--help` lists all options. Paths may be absolute, relative, or start with `~/`.

Exit codes: **0** success; **1** any scan error, collision, or failed conversion;
**2** invalid command usage. Dry runs also return 1 if a scan error or collision
is detected. Running the converter again on NFC names makes no changes.

## Scope and safety

- Converts each entry's basename using NFC, without changing its parent names
  outside the selected scope. A selected folder and its descendants are included.
- Includes hidden files, hidden folders, extensions, and package contents. Choose
  sharing folders rather than application bundles or entire system directories.
- Renames children before their parents; overlapping inputs are handled once.
- Renames symbolic links themselves, including broken links, without following
  their targets. Link target text is unchanged. On normalization-sensitive disks,
  references to renamed paths may need updating, including relative symlinks.
- Preserves the underlying file object, contents, permissions, and metadata by
  renaming rather than copying. Filesystem-maintained timestamps may change.
- Checks for canonical-name collisions before conversion and rechecks each item
  at execution. Existing entries are never overwritten, even if a destination
  appears after the preview. Unsupported exclusive-rename operations are reported
  as errors rather than falling back to an overwriting rename.
- Uses a unique temporary name in the same directory, then the NFC name. If the
  second step fails, it attempts to restore the original name. If restoration
  also fails, it reports the temporary path and stops the remaining batch.
- A batch is **not an all-or-nothing transaction**: successful earlier renames
  remain applied if later items fail. Normal quitting is disabled during work.
  An abrupt kill, power loss, or disk disconnect between the two rename steps can
  leave a `.nfd2nfc-UUID` entry. It is the original item; restore its name manually.

Avoid moving or renaming selected items in other apps while conversion runs.
The converter rejects detected changes since preview, but it does not lock a
whole directory tree against other programs.

## macOS filesystem behavior

NFD and NFC are Unicode *normalization forms*, not different character encodings.
For example, `한` can be represented by three decomposed Hangul Jamo or one
composed syllable. This app changes the representation using canonical NFC;
it does not transliterate names or apply compatibility folding (NFKC).

APFS preserves the supplied normalization but treats canonical variants as the
same name. The temporary rename ensures the new spelling is stored. HFS+ stores
decomposed names, so it cannot retain this conversion. Network shares and other
filesystems may also enforce their own behavior. The app checks the bytes returned
by directory enumeration and reports failure if NFC was not retained. See
[Apple's APFS documentation](https://developer.apple.com/library/archive/documentation/FileManagement/Conceptual/APFS_Guide/FAQ/FAQ.html).

For a disk that cannot retain NFC, place a copy on an APFS destination and convert
that copy. This tool does not create ZIP archives. A later app, copy, or transfer
can normalize names again; conversion cannot control the receiving software.
It also does not fix unrelated Windows filename restrictions or encoding issues.

## Development and tests

```sh
swift build
./scripts/test.sh
python3 scripts/test_cli.py dist/nfd2nfc
swift run nfd2nfc --dry-run "/path/to/folder"
```

- `Sources/NFCCore`: scanning, collision checks, exclusive renames, recovery,
  and byte-level verification.
- `Sources/NFCApp`: SwiftUI window using the shared converter.
- `Sources/NFCCLI`: command-line interface using the shared converter.
- `Tests/NFCCoreTests`: real temporary-filesystem tests plus injected rename
  failures and simulated decomposing-filesystem behavior.

Tests use Swift Testing (Swift 6 or later), included with current Command Line
Tools; the app itself can be built with Swift 5.9 or later. The integration tests
should run on a writable APFS volume. They check Korean
and accented names, nested and hidden items, dry runs, overlapping inputs,
symbolic links, canonical collisions, content preservation, stale previews,
non-overwriting renames, failed-rename recovery, and verification failures.
The test script handles macro plug-in discovery on Command Line Tools versions
that need it. The Python command separately tests the built CLI and its exit codes.

Swift's ordinary `String ==` considers canonically equivalent names equal.
The core therefore uses UTF-8 byte comparisons for spelling checks and path keys,
and canonical comparisons only for collision grouping. See
[Swift String documentation](https://developer.apple.com/documentation/swift/string).
