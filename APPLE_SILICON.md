# DSView on Apple silicon

This branch is DSView v1.3.2 plus the changes needed to build it natively for
arm64 Macs with Homebrew's Qt 6, and a GitHub workflow that publishes a
ready-to-run app.

## Source changes

v1.3.2 does not compile against Qt 6 on macOS. Two fixes, both selected with
`QT_VERSION`, so Qt 5 builds keep using the Qt 5 API:

| File | Change |
|---|---|
| `DSView/pv/mainframe.h`, `mainframe.cpp` | `nativeEvent()` takes `qintptr *result` on Qt 6 instead of `long *`. |
| `DSView/pv/dock/keywordlineedit.cpp` | `QWheelEvent::delta()` no longer exists in Qt 6; uses `angleDelta().y()`. |

One behaviour change, on Qt 5 as well: number fields now ignore wheel events
with no vertical movement. Previously such an event decreased the value.

Upstream `master` has its own fixes for both compile errors. When merging this
branch into it, keep the `master` version of these three files.

## Install a release

Needs an Apple silicon Mac running macOS 15 or later. Homebrew is not needed.

1. Download the `.dmg` from the Releases page and drag DSView to Applications.
2. The app is ad-hoc signed, not notarized, so macOS blocks it at first. Clear
   the quarantine flag once:

   ```sh
   xattr -dr com.apple.quarantine /Applications/DSView.app
   ```

## Build locally

```sh
brew install cmake pkgconf glib libusb fftw boost python@3.15 qtbase qtsvg

cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5
cmake --build build --parallel
```

`CMAKE_POLICY_VERSION_MINIMUM` is needed because the project asks for CMake
2.8.6, which CMake 4 rejects.

The executable is written to `build.dir/DSView`. Run from there it does not
find its firmware, demo data and protocol decoders, so either install it:

```sh
cmake --install build --prefix "$HOME/dsview"
~/dsview/bin/DSView
```

or make the same `.app` and `.dmg` as the workflow:

```sh
.github/package-macos.sh build dist
```

An app packaged locally requires at least the macOS major version it was built
on, because that is what the Homebrew libraries target.

## Publish a release

`.github/workflows/macos-arm64-release.yml` only runs when started by hand:

- on GitHub: Actions → macOS arm64 release → Run workflow, or
- `gh workflow run macos-arm64-release.yml --ref apple-silicon -f tag=v1.3.2-macos-arm64`

GitHub offers the manual trigger only if the workflow file is also on the
repository's default branch.

The run builds DSView, packages it, creates the given tag, and publishes a
release with the `.dmg` and its SHA-256 checksum. It stops if the tag exists.

## What the packaging script does

- Copies Qt, Python with its standard library, and all other Homebrew libraries
  into `DSView.app`.
- Leaves out Python modules that depend on further Homebrew libraries, such as
  `ssl` and `sqlite3`. The bundled decoders do not use them; your own might.
- Fails if anything in the bundle still refers to Homebrew, or if the app does
  not start with Homebrew made unreadable.

## Known issues

- The `sdcard_spi` decoder does not load: v1.3.2 ships it with a syntax error,
  which is fixed in upstream `master`.
- Not yet tested with DSLogic or DSCope hardware.
- `DSView/pv/winshadow.*` still has the Qt 5 `nativeEvent()` signature. It is
  Windows-only and does not affect macOS.
