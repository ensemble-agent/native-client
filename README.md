<p align="center">
  <img src="assets/icon.svg" alt="Ensemble" width="88" height="88" />
</p>

<h1 align="center">Ensemble Native Client</h1>

<p align="center">
  Native Dart/Flutter client for <a href="https://github.com/ensemble-agent/ensemble">Ensemble</a> — multi-user ACP &amp; Direct API AI workspace with isolated per-chat Docker containers.
</p>

## Supported Targets

- **Windows**: `x86_64` & `ARM64`
- **Linux**: `x86_64` & `ARM64`
- **macOS**: `x86_64` & `ARM64`
- **Android**: `ARM64` (`arm64-v8a`)

## Features

- **100% Native Rendering**: Built with Flutter (Impeller/Skia) — zero Electron or WebView.
- **Faithful Ensemble Design & Animations**: Light/Dark ChatGPT-inspired tokens, Ensemble Mint→Cyan→Indigo brand mark, spring-animated sidebar, provider-grouped Model & Thinking Picker, animated centered-to-docked composer, Markdown/LaTeX/syntax-highlighted code blocks, collapsible `Thinking` shimmer, tool call diffs/outputs, interactive ACP permission approval cards, task progress bars, context usage ring, and artifact viewer.
- **System notifications** (Android, Windows, Linux, macOS) for finished responses, errors and permission requests in chats you are not looking at, while the app is running.
- **Downloads**: save workspace files, attachments, images and artifacts through the native save dialog (desktop) or document picker (Android).
- **Diagnostics**: size-capped local log files (Settings → Diagnostics); warnings and errors are also sent to the server's `/api/client-logs`.
- **Android Digital Assistant Integration**:
  - Registers `EnsembleVoiceInteractionService` + `EnsembleVoiceInteractionSessionService` so Ensemble can be chosen as the system Digital Assistant app (power button / assistant gesture).
  - Displays a lightweight native overlay with an Apple-inspired reveal animation, model selector, prompt bar, and a screenshot button that attaches Android's `onHandleScreenshot` screen capture.
  - Pre-warms a cached `FlutterEngine` (`FlutterEngineCache`) while the service/overlay is active so sending a prompt transitions smoothly into the full app with zero cold-start delay.

## Production CI Builds

GitHub Actions (`.github/workflows/build.yml`) builds and publishes release artifacts for:
- `Ensemble-x86_64.AppImage`, `Ensemble-aarch64.AppImage`, `ensemble-linux-x86_64.tar.gz`, and `ensemble-linux-arm64.tar.gz`
- `ensemble-windows-x86_64.zip` and `ensemble-windows-arm64.zip`
- `ensemble-macos-x86_64.zip` and `ensemble-macos-arm64.zip`
- `ensemble-android-arm64.apk` and `ensemble-android-arm64.aab`

### Android Release Signing

Release builds use a persistent signing key so Android updates install in place without uninstalling the app.

1. Generate a keystore once and back it up safely outside Git:
   ```bash
   keytool -genkey -v -keystore ensemble-release.jks \
     -keyalg RSA -keysize 2048 -validity 10000 \
     -alias ensemble
   ```
2. Add these GitHub Actions secrets in repository settings:
   - `ANDROID_KEYSTORE_BASE64` — `base64 -w0 ensemble-release.jks`
   - `ANDROID_KEYSTORE_PASSWORD`
   - `ANDROID_KEY_ALIAS`
   - `ANDROID_KEY_PASSWORD`
3. For local signed builds, create an ignored `android/key.properties` file with `storeFile`, `storePassword`, `keyAlias`, and `keyPassword` (or set `ANDROID_KEYSTORE_PATH`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD`).

Non-release CI builds fall back to the debug key when secrets are absent; tagged/release builds fail if the signing secrets are missing or incomplete. Switching existing installs from debug-signed APKs to the permanent release key requires one final uninstall/reinstall.
