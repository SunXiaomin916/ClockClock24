# ClockClock 24 · Kinetic Desktop

[简体中文](README.zh-CN.md) · English

An independent offline clock with 24 faces, 48 hands, 14 materials and 12 choreographies, inspired by Humans since 1982. This is not an official product or firmware.

Download the existing Windows x64, macOS Electron (Apple Silicon and Intel), Wallpaper Engine and source ZIP packages from [GitHub Releases](https://github.com/SunXiaomin916/ClockClock24/releases/latest). Each package includes Chinese quick-start instructions and comes with a SHA-256 checksum and file manifest. Windows: extract the entire folder and run `ClockClock24.exe`.

![ClockClock 24 preview](preview.jpg)

Choose the platform ZIP from the release assets. GitHub's **Code → Download ZIP** downloads source code, not a ready-to-run desktop app. Local builds write packages to `release/`; binaries are distributed through Releases and are not tracked in Git.

## Native macOS desktop

Build a single Apple Silicon + Intel app for macOS 13 or later. SwiftUI and AppKit provide the settings window, menu bar and click-through desktop layer. Core Animation moves the hands and blends the metal highlights, with all 14 materials and 12 choreographies available offline. Choose the primary display or all displays. The app uses a separate preferences domain and an optional system login item.

**ProMotion** works by default. Each display requests its own refresh rate during motion, up to 120 FPS on a 120 Hz MacBook display on either battery or AC. macOS controls the actual cadence. The clock stops requesting frames when the hands settle. You can also select a manual rate or Eco mode.

On a Mac with Xcode Command Line Tools (macOS 14 SDK or later), Node.js 22.12+ and Python 3, run the following from the repository root. These commands need no npm dependencies.

```sh
npm run build:macos:native
open "build/macos-native/ClockClock24-macOS/ClockClock 24.app"
```

The build writes `release/ClockClock24-3.0.0-macOS-universal.zip`, a SHA-256 checksum and a file manifest. Move the app to Applications before opting into launch at login. Use **C** for settings, **D** to play a choreography and **F** for full screen. Closing the window leaves the menu-bar clock running. Quit from the menu bar to restore the desktop.

Local builds use an ad hoc signature by default. Public distribution needs Developer ID signing and [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). See [Mac instructions in Chinese](docs/macOS原生版使用说明.txt). Run `npm run test:macos` in a logged-in graphical session to exercise the native app with isolated preferences and a simulated login service. On macOS 14 or later, `npm run profile:macos` samples presentation-layer angles and frame intervals on the desktop.

## Existing Electron and Wallpaper Engine editions

The separate v3.0.0 macOS arm64 and x64 packages were cross-packaged on Windows and have their own [installation steps](docs/macOS使用说明.txt). They were not tested on a Mac or notarized. To switch editions, turn off login launch in the old app and quit it first.

Electron desktop apps provide a tray/menu-bar entry, a primary-display wallpaper toggle, pause and opt-in launch at login. Wallpaper Engine manages its own startup and screensaver integration.

Double-click `index.html` for browser preview, or run `npm start` and open `http://127.0.0.1:8765/?dev=1`. `npm test` runs the core tests without dependencies.

Electron desktop development requires Node.js 22.12+, `npm ci`, and Python 3 for ZIP creation. Windows packaging uses the built-in .NET Framework C# compiler. Set `CC24_PYTHON` to a Python executable if necessary.

```text
npm run build:windows
npm run desktop
npm run build:macos
npm run build:wallpaper
npm run build
```

On Windows, macOS cross-packaging requires permission to create symbolic links. Public Mac distribution requires signing, notarization and testing on a Mac.

See [the Chinese guide](README.zh-CN.md), [build instructions](docs/构建说明.zh-CN.md), and [historical implementation notes](docs/开发与历史验证.zh-CN.md).
