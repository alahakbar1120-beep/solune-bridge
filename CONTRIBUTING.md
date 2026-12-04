# Contributing to Solune Bridge

Use a GitHub issue to report an install, connection or transfer problem, or to propose a change. Mention the app version, operating system, relevant UI language and whether you used the Windows installer, portable ZIP or Android APK. Use sample data in screenshots. Report security issues privately as described in [SECURITY.md](SECURITY.md).

Follow the [build instructions](README.md#build-from-source) and run `flutter analyze` and `flutter test`. The cloud tests use a local WebDAV fixture and require no Koofr credentials. Widget tests cover login, transfer history, text editing and other UI behavior.

In your pull request, describe the user-visible change and list your checks. For changes to transfer or deletion logic, include how you checked retries, existing data and partial failures. For UI changes, include screenshots with sample data. Keep build output, keystores and local settings out of your commits.

Changes under `packages/desktop_drop` must preserve the bundled plugin's license. Keep platform-specific changes in the matching platform directory when practical.
