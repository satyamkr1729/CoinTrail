# Cointrail

Standalone Flutter test app for turning bank and wallet emails into structured transaction records. The project includes Android and iOS targets.

## Try the rule workflow

1. Open **Demo inbox** and select **Card payment at Northstar Coffee**. This sample shows an HTML email converted to a plain-text table.
2. Select **Create rule**. Long-press to select each value, then label the amount, merchant, and optional payment instrument. Mark the changing reference number as **Ignore text**. The surrounding field names and separators become part of the template.
3. Save the rule. Open **Card payment at Metro Market**, choose **Test rules**, and confirm the extracted values. **Save transaction** writes the match to SQLite. Repeating this step on the same message leaves one record in **Matches**.
4. Try **Your statement is ready** to check that another email from the same sender does not match the card payment rule.

Use **Rules → Edit** to reopen the original email and change its labels or ignored text. Rules created before the app saved email samples ask you to select the original message in the inbox once. Saving changes keeps the existing rule and stores the sample on the device.

**Transaction date** and **Transaction time** are optional labels. Each valid capture overrides the corresponding part of the email's sent timestamp. Cointrail reads ambiguous numeric dates as day-first and uses the email's original time zone unless the selected time includes an offset.

## Connect a mailbox

Choose **Add mailbox** and enter its IMAP hostname, TLS port (usually 993), username, and password or provider-issued app password. The prototype supports read-only INBOX access over implicit TLS. Providers or accounts that require OAuth-only IMAP sign-in need a separate sign-in integration. Credentials are stored in Android Keystore-backed storage or iOS Keychain. Rules and saved transactions stay in the app's local SQLite database.

For Gmail, use `imap.gmail.com` on port `993`, your full email address, and a [Google app password](https://support.google.com/accounts/answer/185833). App passwords require 2-Step Verification and may be unavailable on some accounts.

Existing messages can be paged and tested manually. For live mailboxes, Cointrail checks for new messages at launch, on resume, on refresh, and about every five minutes while the app is active. It compares each new message with rules for that sender and saves the first matching rule with the most fixed text. If two rules have equal amounts of fixed text, a stable rule ID breaks the tie. The raw message's SHA-256 hash is the transaction's primary key. The prototype limits individual messages to 10 MiB. Scheduled sync while the app is closed is outside this test workflow.

## Development setup

The project was created with Flutter 3.50.4 (Dart 3.14.4). Install Flutter and the Android SDK, and make sure the Flutter and Android toolchain checks pass in `flutter doctor -v`.

From the project directory, install dependencies and verify the code.

```sh
flutter pub get
flutter analyze
flutter test
```

## Android development

The Android project uses SDK API 36, Android SDK Build-Tools, and the Flutter-managed Gradle wrapper. Flutter 3.50.4 uses NDK 28.2.13676358. Java 21 is installed on the development machine.

Build a debug APK from the project directory.

```sh
flutter build apk --debug
```

The first build downloads the Android tooling and build dependencies it needs. The APK is created at `build/app/outputs/flutter-apk/app-debug.apk`.

### Android emulator

For an x86_64 Linux development machine with KVM access, install the emulator and Android 16 (API 36) system image using the Android SDK command-line tools.

On Arch Linux, install the emulator's native runtime libraries if missing.

```sh
sudo pacman -S --needed libpulse libxi libxkbfile libbsd libsm libice
```

```sh
sdkmanager --install 'emulator' 'system-images;android-36;google_apis;x86_64'
"$ANDROID_HOME/emulator/emulator" -accel-check
avdmanager create avd -n cointrail_api36 -k 'system-images;android-36;google_apis;x86_64' -d medium_phone
```

Start the virtual device and keep the emulator running.

```sh
"$ANDROID_HOME/emulator/emulator" -avd cointrail_api36 -gpu software
```

Inside an Incus container without access to a graphical display, run the emulator headlessly instead.

```sh
"$ANDROID_HOME/emulator/emulator" -avd cointrail_api36 -no-window -no-audio -gpu swiftshader
```

KVM accelerates the virtual device independently of the graphics rendering mode.

### Run and debug

Start the emulator or connect an Android device with developer options and USB debugging enabled. Check the connection and launch the app in debug mode.

```sh
adb devices -l
flutter devices
flutter run -d <device-id>
```

During `flutter run`, press `r` for hot reload, `R` for hot restart, or `q` to quit. In a second terminal, use `flutter logs -d <device-id>` to view device logs.
