# hey-gui

A personal GUI for reading the HEY Imbox. It signs in to HEY with OAuth and calls the HEY API
directly (see `hey-compatible-client-api.md`). You can read threads, search, and mark threads as
seen. There are two implementations of the same features.

| Directory | Implementation | OS |
| --- | --- | --- |
| `Go/` | Go + [Gio](https://gioui.org) | macOS, Linux |
| `Apple/` | SwiftUI | macOS, iOS and iPadOS 27 or later, with an Apple Watch companion (watchOS 27 or later) |

## Sign-in

Press "Sign In with HEY". The app opens HEY's sign-in page in the browser (on iPhone and iPad,
an in-app browser sheet) and receives the redirect on a loopback port
(`http://127.0.0.1:PORT/callback`). It uses the hey CLI's public
OAuth client ID with PKCE.

## Build and install

### Go/

```sh
cd Go
make build     # builds build/HeyGUIGo.app (macOS)
make install   # copies it to /Applications (override with APP_DIR)
make linux     # Linux: installs ~/.local/bin/hey-gui-go, icons and a desktop entry under ~/.local/share
```

`make linux` installs to `BIN_DIR` and `DATA_DIR`, which can be overridden. Building on Linux
needs the development headers Gio uses: Vulkan, Wayland, X11, xkbcommon and so on. On Arch
Linux, these are `vulkan-headers`, `wayland`, `libx11`, `libxkbcommon-x11`, `libxcursor`,
`libxfixes` and `mesa`.

At run time on Linux, the app uses Noto Sans CJK for Japanese text, and Noto Color Emoji and
Noto Sans Symbols 2 for emoji and symbols. On Arch Linux, these are `noto-fonts-cjk`,
`noto-fonts-emoji` and `noto-fonts`. Without them, these characters are drawn in another
installed font that has them, or as empty boxes.

Tests:

```sh
cd Go
go vet ./... && go test ./...
```

### Apple/

Requires xcodegen and Xcode.

```sh
cd Apple
make build     # generates the project with xcodegen and builds Release
make install   # copies it to /Applications (override with APP_DIR)
```

For iPhone and iPad, run `make generate`, open `HeyGUI.xcodeproj` in Xcode, and run the
HeyGUI scheme on the device.

To upload to TestFlight (internal testing only):

```sh
cd Apple
make testflight         # archives for iOS and macOS and uploads both
make testflight-iOS     # iOS only
make testflight-macOS   # macOS only
```

The build number is the time `make` started (`YYYYMMDD.HHMM`). Signing and upload use the
Apple ID signed in to Xcode. The macOS app runs in App Sandbox, as App Store Connect requires.

## Cache and settings

The Imbox and threads are cached so they show instantly on the next launch.

- Go/: the cache is in `os.UserCacheDir()/hey-gui` (`~/Library/Caches/hey-gui` on macOS,
  `~/.cache/hey-gui` on Linux). Settings are in `os.UserConfigDir()/hey-gui/config.json`, and
  the OAuth tokens and install ID in `credentials.json` and `install_id` next to it.
- Apple/: the cache and the OAuth tokens and install ID are in the app's container. On macOS,
  that is `~/Library/Containers/com.ssig33.HeyGUI`.
