# Creativeklux apps

One Flutter app for **Windows, Mac, iPhone/iPad and Android**. It runs
[app.creativeklux.com](https://app.creativeklux.com), so every feature and
fix on the web is in the apps the moment it ships. No app update is needed.

## What the apps add

| | Phones | Mac / Windows |
|---|---|---|
| Stays signed in | ✓ | ✓ |
| Save creatives | to Photos (album "Creativeklux") | to Downloads |
| Share sheet | Instagram, WhatsApp… | – |
| Camera / file upload | ✓ | file picker |
| Push notifications | Firebase (setup below) | desktop notifications, checked every minute |
| Tray icon, menu | – | Creative Studio, Magic Studio, Smart Inbox, Social Content |
| Global shortcut | – | Ctrl+Shift+K (Windows), Cmd+Shift+K (Mac) |
| Offline screen, pull to refresh, back button | ✓ | ✓ (no pull to refresh) |

Closing the desktop window keeps Creativeklux in the tray so notifications
keep coming; quit from the tray menu.

Downloads made by the web app (exports, `blob:` and `data:` links, normal
download links) and `navigator.share` are handled by a small script the app
injects, so the web app needs no changes. Account-connect and sign-in pages
open in an in-app popup so their callback reaches the web app; other sites
open in the browser.

App id on every platform: `com.creativeklux.app`.

## Builds

Every push to `main` builds all four apps (GitHub Actions → the run →
**Artifacts**): Android APK + AAB, Windows zip, Mac zip, iOS (unsigned).

Locally: `flutter pub get`, then `flutter run` or
`flutter build apk | appbundle | windows | macos | ios`.
Mac and iOS builds need a Mac with Xcode; Windows builds need Windows.

## Push notifications (phones)

1. Create a Firebase project, add an Android app `com.creativeklux.app` and
   an iOS app `com.creativeklux.app`.
2. Download `google-services.json` and `GoogleService-Info.plist`.
3. Add them as repository secrets, base64-encoded:
   `GOOGLE_SERVICES_JSON_B64`, `GOOGLE_SERVICE_INFO_PLIST_B64`
   (`base64 -w0 google-services.json` on Linux, `base64 -i file` on Mac).
4. iOS: upload an APNs key in Firebase → Project settings → Cloud Messaging.
5. Server: the Creativeklux API needs the Firebase service account to send
   pushes (installed separately).

Without these files the apps run normally, just without phone push.

## Store releases

- **Android (Google Play)**: create an upload keystore, then add secrets
  `ANDROID_KEYSTORE_B64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`,
  `ANDROID_KEY_PASSWORD`. Upload `app-release.aab` to Play Console.
- **iOS (App Store)**: needs an Apple Developer account; sign and upload from
  Xcode or add signing to CI.
- **Mac**: sign and notarize with the Apple Developer account to share
  outside the App Store without warnings.
- **Windows**: the zip runs as is; it needs Microsoft Edge WebView2 (built
  into Windows 11). An installer (MSIX) can be added later.
