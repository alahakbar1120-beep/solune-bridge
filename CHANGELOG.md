# Changelog

## 1.3.1

Public release candidate. The application version in source is `1.3.1+5`.

- Windows and Android exchange files and text through Koofr over WebDAV.
- Windows supports file drag and drop. Android accepts files through the share menu and keeps active transfers in a foreground service.
- The library supports history search, rename and delete. The editor keeps local drafts. The photo editor can crop and save a copy.
- Transfers show progress and support cancellation and retry. The app verifies downloads using SHA-256.
- Light, dark and system themes share the Solune accent color. The release script produces a portable Windows ZIP and checks the signer before replacing an existing APK.

These notes describe the release candidate as a whole. Windows and Android packages should be verified against the same source version before release.
