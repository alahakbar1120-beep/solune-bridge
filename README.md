<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/solune-bridge.svg">
    <img src="docs/solune-bridge-light.svg" alt="Solune Bridge" width="860">
  </picture>
</p>

# Solune Bridge

Send files and text between Windows and Android through your own Koofr account. Send a file now and open it on the other device later, even if the receiving device was offline when you sent it. Both devices need internet access to exchange data with Koofr.

A [Koofr account](https://koofr.eu/) is required. Solune Bridge uses Koofr as the shared storage for your devices. The current app interface is in Russian.

## What you can do

- Send files in either direction. Drop files into the Windows app or send them to Solune Bridge from the Android share menu.
- Write and send text, keep local drafts, and find previous transfers in the searchable library.
- Download, rename, and delete entries. Crop a photo before saving a copy.
- Monitor active transfers and retry interrupted work. The app checks downloaded file contents against a SHA-256 digest.
- Use the same Koofr folder on both devices. The app works without a direct connection between the devices.

## Screenshots

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/windows-dark.png">
    <img src="docs/screenshots/windows-library.png" alt="Solune Bridge on Windows with a sample file and text in recent transfers" width="840">
  </picture>
</p>

The Windows home screen uses sample transfers. [View light mode](docs/screenshots/windows-library.png) or [view dark mode](docs/screenshots/windows-dark.png).

<details>
  <summary>Koofr connection screen</summary>
  <p align="center"><img src="docs/screenshots/koofr-setup.png" alt="Koofr email and app password fields on a compact screen" width="280"></p>
</details>

## Download and install

Use the files attached to the same version on [GitHub Releases](https://github.com/alahakbar1120-beep/solune-bridge/releases).

| Platform | File | Installation |
| --- | --- | --- |
| Windows 11 x64 | `SoluneBridge-Setup.exe` | Run the installer and open Solune Bridge from the Start menu. |
| Windows 11 x64, portable | `SoluneBridge-Windows-x64.zip` | Extract the entire ZIP, then run `SoluneBridge.exe` from the extracted folder. Keep the DLLs and `data` folder beside the EXE. |
| Android 7.0 or later | `SoluneBridge.apk` | Open the APK. If Android prompts for permission, allow installs for the app you used to open it. |

The Windows packages currently use unsigned executables. Use the release checksums to compare your downloads with the files listed for that release. In PowerShell, run `Get-FileHash -Algorithm SHA256 .\SoluneBridge-Setup.exe` and compare the result with `SHA256SUMS.txt`.

## Connect your Koofr account

1. [Create a Koofr account](https://koofr.eu/help/create-account/how-can-i-create-an-account/) on the official Koofr site. If you sign up by email, activate the account with the link Koofr sends you.
2. In the [Koofr web app](https://app.koofr.net/), open your profile menu, then go to **Preferences → Password → App passwords**. Generate a password named `Solune Bridge (Windows)`. Generate another named `Solune Bridge (Android)`. Use the [Koofr app password guide](https://koofr.eu/help/linking-koofr-with-desktops/how-to-generate-an-application-specific-password-in-koofr/) if you need help finding the menu.
3. Open Solune Bridge on Windows. Enter your Koofr email under **Электронная почта** and the Windows app password under **Пароль приложения**. Select **Подключиться**. Koofr WebDAV requires the generated app password.
4. If Solune Bridge asks to create its folder, select **Создать**. On Android, repeat the connection using the same Koofr email and the Android app password.
5. Send a small text or file from the first device. On the other device, open the library and check for that entry. Refresh if it has not appeared yet.

If Koofr rejects the connection, confirm the account email and generate a fresh app password for the affected device. See [Koofr WebDAV connection help](https://koofr.eu/help/koofr_with_webdav/why-does-my-webdav-connection-not-work/).

## Architecture

```text
Windows Flutter app  ── HTTPS/WebDAV ──┐
                                       ├── Koofr / Solune Bridge
Android Flutter app  ── HTTPS/WebDAV ──┘
```

The Flutter clients share the Dart transfer queue, library, text editor and cloud state. The [WebDAV client](lib/src/webdav.dart) sends authenticated requests to Koofr. [Cloud storage and sync](lib/src/cloud_space.dart) manage the shared catalog and policy. [Local storage](lib/src/local_store.dart) manages credentials, drafts, cache and download records. Android uses native code for the share sheet and active transfer service. Windows uses a bundled desktop drop plugin for native drag and drop.

## Build from source

Use Windows for the release script. The project uses Flutter 3.50 and Dart 3.14. Install Visual Studio 2022 Build Tools with Desktop development with C++, Windows SDK, CMake and ATL for Windows builds. Install Inno Setup for the installer. For Android, install SDK platform 36 and build tools, the NDK reported by Flutter, and JDK 21 as used in the local build environment.

Clone the repository and run the build checks:

```powershell
git clone https://github.com/alahakbar1120-beep/solune-bridge.git
Set-Location solune-bridge
flutter doctor -v
flutter pub get
flutter analyze
flutter test
.\packaging\build-release.ps1
```

Use `-Platform Windows` or `-Platform Android` to build one platform. Pass `-Flutter`, `-Jdk`, or `-Inno` if needed. The script writes packages and checksums to `release/`. For unsigned development builds, run `flutter run -d windows` or select a connected Android device with `flutter devices` and use its ID with `flutter run -d`.

Android updates need the original signing key and a higher build number. The script can create a local signing key for a first build. Release maintainers can provide the existing key and password through `SOLUNE_KEYSTORE` and `SOLUNE_KEY_PASSWORD`. Keep signing material outside the repository. To build into a separate directory for testing, pass `-OutputDirectory release/test-build`.

## Privacy and security

Solune Bridge sends file contents, text and transfer metadata to Koofr. It connects through HTTPS, rejects redirects on authenticated WebDAV requests and uses platform secure storage for the Koofr email and app password. The app verifies download integrity with SHA-256. It does not add end-to-end encryption.

Local drafts, cached metadata and downloaded files can remain on a device after you disconnect. Disconnecting removes the saved login. To invalidate an app password, revoke it in Koofr. Delete local copies separately when needed. See [Koofr’s Privacy Policy](https://koofr.eu/privacy/) and [Security](SECURITY.md) before sharing logs or reporting a security issue.

## Roadmap and contributing

See the [roadmap](ROADMAP.md) for proposed work, the [changelog](CHANGELOG.md) for version notes, and [contributing](CONTRIBUTING.md) for testing and pull requests.
