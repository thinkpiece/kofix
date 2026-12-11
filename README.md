# Korean Filename Fix

A native macOS app and Terminal command that repair Korean file and folder
names, in place. File contents are never edited.

- **Encoding repair.** A name whose CP949 (EUC-KR) bytes were read as Western
  European text, such as `È¸ÀÇ·Ï.txt`, is restored to `회의록.txt`. This
  happens with archives and transfers from older Windows software.
- **NFC normalization.** macOS often stores names decomposed (NFD), which
  Windows shows as separated jamo. Names are converted to Unicode NFC. This
  also works for other canonically decomposed Unicode names.

Both repairs run in one scan, and every rename can be previewed first.

## Build and open

Requires macOS 13 or later and Apple's Xcode Command Line Tools (Swift 5.9+).
There are no third-party dependencies. If needed, install the tools with
`xcode-select --install`.

```sh
./scripts/build.sh
open "dist/Korean Filename Fix.app"
```

The build produces:

- `dist/Korean Filename Fix.app` — the native app. You can copy it to Applications.
- `dist/Korean Filename Fix.zip` — the app bundle packaged for sharing.
- `dist/kofix` — the standalone Terminal command.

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
3. Click **Fix Names**. The app verifies each stored name and reports results.

**Choose…** also accepts multiple selections. ⌘O opens the picker. You can drag
files onto the app icon in Finder. Scan errors and name collisions are displayed;
other eligible entries can still be fixed.

Each preview row shows the resulting name, the current path, and the kind of
repair: **Encoding** for a restored Korean name, **NFD → NFC** for a
normalization (NFD and NFC often look identical on macOS, so the row shows the
UTF-8 byte counts). In the current path, invisible and control characters such
as the soft hyphen are written as escapes like `\u{AD}`.

**Restore mis-encoded names** sets how far encoding repair goes:

- **Off** — NFC normalization only.
- **Confident only** (default) — restores names that are very unlikely to be
  valid Western text.
- **Include uncertain** — also restores names that could be either. See
  [How mis-encoded names are recognized](#how-mis-encoded-names-are-recognized).

At the default level, uncertain names are listed as **Uncertain · Not restored**
with the Korean name they would get, so you can decide. Names that need no
change appear in grayscale and are never added to the rename queue.

## Terminal

Preview a folder without modifying it:

```sh
./dist/kofix --dry-run "$HOME/Documents/Shared"
```

Fix all filenames and folder names inside it, including the selected folder:

```sh
./dist/kofix "$HOME/Documents/Shared"
```

Fix a single file, or several files/folders:

```sh
./dist/kofix "/path/to/한글 문서.pdf"
./dist/kofix "/path/to/자료" "/path/to/another file.txt"
```

Options:

```sh
./dist/kofix --shallow "/path/to/자료"            # the folder and its immediate children only
./dist/kofix --nfc-only "/path/to/자료"           # NFC normalization only
./dist/kofix --include-uncertain "/path/to/자료"  # also restore uncertain names
```

Use `--` before paths beginning with `-`. Quote paths containing spaces.
`--help` lists all options. Paths may be absolute, relative, or start with `~/`.

A dry run prints one line per entry: `FIX` for an encoding repair, `NFC` for a
normalization, `SKIP` for a blocked rename, and `MAYBE` for an uncertain name
that is left alone unless `--include-uncertain` is given. A real run prints `OK`
with the kind of each finished rename; a repair made with `--include-uncertain`
stays marked `[encoding, uncertain]`. Control and invisible characters in
filenames are printed as escapes.

A path is resolved the way the system resolves it: a symbolic link is followed
before a `..` after it, and a missing folder anywhere in the path is an error.

Exit codes: **0** success; **1** any scan error, collision, or failed rename;
**2** invalid command usage. Dry runs also return 1 if a scan error or collision
is detected. Uncertain names that were left alone do not change the exit code.
Running the command again on fixed names makes no changes.

## How mis-encoded names are recognized

A name is treated as mis-encoded Korean when all of this holds:

1. Every character is a Latin-1 or Windows-1252 character, so the name maps
   back to one byte per character. Decomposed accents are composed first.
2. Those bytes are valid CP949 from start to end.
3. The result contains at least one of the 2,350 common Hangul syllables of
   KS X 1001. Rare extension syllables alone do not count, because names like
   `20°C.txt` and `Ärzte.mp3` also decode to one.

Some valid Western names pass all three: `DECLARAÇÃO.pdf` decodes to
`DECLARA플O.pdf`, and `8½×11 in.pdf` to `8쌓11 in.pdf`. No rule can tell one
isolated pair of characters from one Korean syllable, so names are split into
two groups:

- **Confident.** Two or more Korean syllables in a row whose original bytes mix
  accented letters with symbols, as Korean text read as Latin-1 normally does
  (`ÇÑ±Û`). Also a syllable shown with a soft hyphen outside a Latin word,
  which covers frequent names like `1강.mp4` and `12화.mp4`.
- **Uncertain.** Everything else: isolated syllables (`3월 5일.xlsx`, `집.txt`),
  and runs that are all letters or all symbols (`의학.pdf`, `내가.txt`, and
  Western names such as `Spacer 1½×¾×6 in.step` or `ÆØÅæøå-font.svg`).

This is a heuristic. A valid Western name can still be classified confident if
it has four consecutive non-ASCII characters that mix letters with symbols
(for example `Spot 1½×½Å.tif`). Preview first when a folder holds such names,
or use **Off** / `--nfc-only` for it. A name that is already broken in another
way, such as `MÃ¼nchen.jpg` (UTF-8 read as Latin-1), is not repaired correctly
by this tool and may be rewritten as Korean.

A restored name is always NFC. A few compatibility characters that CP949
contains, such as some duplicate hanja and the ångström sign, become their
standard equivalents.

## Scope and safety

- Fixes each entry's basename, without changing its parent names outside the
  selected scope. A selected folder and its descendants are included.
- Includes hidden files, hidden folders, extensions, and package contents. Choose
  sharing folders rather than application bundles or entire system directories.
- Renames children before their parents; overlapping inputs are handled once.
- Renames regular files, folders and symbolic links only. Pipes, sockets and
  device files keep their names.
- Renames symbolic links themselves, including broken links, without following
  their targets. Link target text is unchanged. References to renamed paths may
  need updating, including relative symlinks.
- Preserves the underlying file object, contents, permissions, and metadata by
  renaming rather than copying. Filesystem-maintained timestamps may change.
- Checks for name collisions before renaming and rechecks each item at
  execution. A rename is blocked when another entry of the folder already has
  the new name, or would get the same one; none of them is renamed. On a volume
  that ignores letter case, names that differ only in case count as the same
  name. Existing entries are never overwritten, even if a destination appears after the
  preview. Unsupported exclusive-rename operations are reported as errors
  rather than falling back to an overwriting rename.
- An encoding repair is one exclusive rename. An NFC conversion uses a unique
  temporary name in the same directory, then the NFC name. If the second step
  fails, it attempts to restore the original name. If restoration also fails,
  it reports the temporary path and stops the remaining batch.
- A batch is **not an all-or-nothing transaction**: successful earlier renames
  remain applied if later items fail. Normal quitting is disabled during work.
  An abrupt kill, power loss, or disk disconnect between the two steps of an NFC
  conversion can leave a `.kofix-UUID` entry. It is the original item; restore
  its name manually.

Avoid moving or renaming selected items in other apps while a run is in progress.
The tool rejects detected changes since preview, but it does not lock a
whole directory tree against other programs.

## macOS filesystem behavior

NFD and NFC are Unicode *normalization forms*, not different character encodings.
For example, `한` can be represented by three decomposed Hangul Jamo or one
composed syllable. NFC conversion changes the representation using canonical NFC;
it does not transliterate names or apply compatibility folding (NFKC).

APFS preserves the supplied normalization but treats canonical variants as the
same name. The temporary rename ensures the new spelling is stored. HFS+ stores
decomposed names, so it cannot retain NFC. Network shares and other
filesystems may also enforce their own behavior. The app checks the bytes returned
by directory enumeration and reports failure if NFC was not retained. See
[Apple's APFS documentation](https://developer.apple.com/library/archive/documentation/FileManagement/Conceptual/APFS_Guide/FAQ/FAQ.html).

For a disk that cannot retain NFC, place a copy on an APFS destination and fix
that copy. This tool does not create ZIP archives. A later app, copy, or transfer
can normalize names again; the tool cannot control the receiving software.
It also does not fix unrelated Windows filename restrictions, or encoding
problems other than CP949 read as Latin-1 or Windows-1252.

## Development and tests

```sh
swift build
./scripts/test.sh
python3 scripts/test_cli.py dist/kofix
swift run kofix --dry-run "/path/to/folder"
```

- `Sources/NFCCore`: scanning, encoding repair (`EncodingRepair.swift`),
  collision checks, exclusive renames, recovery, and byte-level verification.
- `Sources/NFCApp`: SwiftUI window using the shared converter.
- `Sources/NFCCLI`: command-line interface using the shared converter.
- `Tests/NFCCoreTests`: detection tables with expected values from Python's
  `cp949` codec, real temporary-filesystem tests, injected rename failures, and
  simulated decomposing-filesystem behavior.

Tests use Swift Testing (Swift 6 or later), included with current Command Line
Tools; the app itself can be built with Swift 5.9 or later. The integration tests
should run on a writable APFS volume. They check Korean
and accented names, mis-encoded names at each repair level, nested and hidden
items, dry runs, overlapping inputs, symbolic links, collisions, content
preservation, stale previews, non-overwriting renames, failed-rename recovery,
and verification failures.
The test script handles macro plug-in discovery on Command Line Tools versions
that need it. The Python command separately tests the built CLI and its exit codes.

CP949 decoding follows Python's `cp949` codec. Foundation's converter differs in
190 two-byte codes (the user-defined rows, and the euro and registered signs);
`EncodingRepair.swift` corrects those.

Swift's ordinary `String ==` considers canonically equivalent names equal.
The core therefore uses UTF-8 byte comparisons for spelling checks and path keys,
and groups entries for collision checks by the bytes of their NFC target name. See
[Swift String documentation](https://developer.apple.com/documentation/swift/string).
