<p align="center">
  <img src="assets/banner.svg" alt="Ensemble Native — Many agents. Every screen." width="100%" />
</p>

<h1 align="center">Ensemble Native</h1>

<p align="center">
  <a href="https://github.com/ensemble-agent/native-client/releases"><img src="https://img.shields.io/github/v/release/ensemble-agent/native-client?style=flat-square&color=10B981" alt="Latest release" /></a>
  <a href="https://github.com/ensemble-agent/ensemble"><img src="https://img.shields.io/badge/workspace-ensemble-06B6D4?style=flat-square" alt="Ensemble workspace" /></a>
  <a href="https://github.com/ensemble-agent/ensemble/blob/main/docs/branding.md"><img src="https://img.shields.io/badge/brand-guidelines-6366F1?style=flat-square" alt="Brand guidelines" /></a>
</p>

<p align="center"><strong>Many agents. Every screen.</strong><br />Native Flutter client for your self-hosted Ensemble workspace.</p>

<p align="center"><em>Inspired by <a href="https://github.com/pingdotgg/t3code">T3 Code</a> and <a href="https://github.com/LibreChat-AI/LibreChat">LibreChat</a>.</em></p>

![Ensemble Native desktop client](screenshots/desktop.png)

> [!NOTE]
> Rolling and cutting-edge changes are always added to the [web workspace](https://github.com/ensemble-agent/ensemble) first and brought to the native client afterward. If you want the latest features as soon as they land, you may occasionally need to use the browser version.

## What you get

- **100% native Flutter** — no Electron or WebView; crisp Impeller/Skia rendering with spring animations on Linux, macOS, Windows and Android.
- **Faithful Ensemble workspace** — streaming thoughts, plans, tool diffs, ACP permission cards, context ring, model/thinking picker, artifacts, files and terminal.
- **Desktop & Android** — x86_64 and ARM64 builds for desktop, plus ARM64 Android APKs/AABs and Android Digital Assistant integration.
- **Fits your flow** — system notifications, native save dialogs, downloads, diagnostics and light/dark themes that match the web app.

## Download

Grab the latest binaries from [GitHub Releases](https://github.com/ensemble-agent/native-client/releases):

`Linux` (AppImage, tar.gz) · `macOS` (zip) · `Windows` (zip) · `Android` (APK, AAB)

## Build from source

```bash
flutter pub get
flutter run -d linux      # or macos, windows, android
```

Release builds are produced by GitHub Actions in [`.github/workflows/build.yml`](.github/workflows/build.yml). Android release signing is documented there.

## Links

- [Ensemble workspace](https://github.com/ensemble-agent/ensemble) · [Brand guidelines and assets](https://github.com/ensemble-agent/ensemble/blob/main/docs/branding.md)
- [Live deployment](https://chat.kkuczewski.xyz) · [Device control docs](docs/device-control.md)
