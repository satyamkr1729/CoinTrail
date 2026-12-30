# Cointrail

Standalone Flutter test app for turning bank and wallet emails into structured transaction records. The project includes Android and iOS targets.

## Try the rule workflow

1. From the **App menu**, open **Email rules** and select **Create & test rules**. In the Inbox, open a bank or wallet receipt to preview its email.
2. Select **Create rule** in the email preview and choose **Debit** or **Credit**. Long-press to label the amount, selecting just the number, such as `1,250.50` from `INR 1,250.50`. You can label a merchant or payment instrument in the email or enter one under **Optional Label value**. Transactions without a merchant show **Not Available**. Mark changing text such as a reference number as **Ignore text**.
3. Save the rule to return to **Email rules**. To check what it extracts, open the Inbox again with **Create & test rules**, open another receipt, and choose **Test rules**. **Save transaction** writes one record to SQLite per matching email.

Use **Edit** on a rule in **Email rules** to open its stored email and change its labels or ignored text.

**Transaction date** and **Transaction time** are optional labels. An invalid selection shows a warning on its label and uses the corresponding part of the email's sent timestamp when saving a transaction. Cointrail reads ambiguous numeric dates as day-first. A valid transaction time uses its explicit offset when supplied and the device's time zone otherwise.

## Scan mailboxes and view transactions

In **Email rules**, choose **Scan mailbox**, select a connected mailbox and an inclusive range of email sent dates, and start the scan. Cointrail shows its progress while applying your rules, then returns to **Transactions** and reports how many entries were added. Rules can assign a different transaction date from the email body. Entries outside the current date filter stay hidden until you change it. Repeating a scan preserves existing entries and saves any missing matches.

**Transactions** is the home screen. Filter it by date with **Current month** (the default), **Last month**, **Current year**, or **Date range**, and by type with **All**, **Credit**, or **Debit**. You can also search by description or merchant. The **Money in** and **Total Spends** cards follow only the date filter. Entries are grouped by device-local date, and the total beside each date sums its listed debits. Amounts are stored as exact hundredths and displayed to two decimal places.

To delete transactions, long-press one, tap any others you want to include, and choose **Delete** in the floating bar. You can also choose **Delete transaction** on a transaction's details page. Deleting removes only the local record, and you can capture it again from its email.

## Connect a mailbox

Choose **Connect mailbox** on **Transactions** when no mailbox is connected, or **Add mailbox** in the Inbox. Enter the IMAP hostname, TLS port (usually 993), username, and password or provider-issued app password. The prototype supports read-only INBOX access over implicit TLS. Providers or accounts that require OAuth-only IMAP sign-in need a separate sign-in integration. Credentials are stored in Android Keystore-backed storage or iOS Keychain. Rules and saved transactions stay in the app's local SQLite database.

For Gmail, use `imap.gmail.com` on port `993`, your full email address, and a [Google app password](https://support.google.com/accounts/answer/185833). App passwords require 2-Step Verification and may be unavailable on some accounts.

In the Inbox, you can switch or disconnect mailboxes, search and page through messages, and use **Refresh inbox** to reload the list and request a sync. On Android, Cointrail also requests a sync on launch and resume. WorkManager schedules a background check every 15 minutes when a network is available. Android decides when a scheduled check can run. The Inbox displays cached headers from the last successful check, including emails that produced no transaction. On iOS, live sync checks about every five minutes while the app is active, as well as on launch, resume, and refresh.

Cointrail compares new messages with rules for that sender and saves the first matching rule with the most fixed text. If two rules have equal amounts of fixed text, a stable rule ID breaks the tie. The raw message's SHA-256 hash is the transaction's primary key. The prototype limits individual messages to 10 MiB.

## Development setup

The project was created with Flutter 3.50.4 (Dart 3.14.4). Install Flutter and the Android SDK, and make sure the Flutter and Android toolchain checks pass in `flutter doctor -v`.

From the project directory, install dependencies and verify the code.

```sh
flutter pub get
flutter analyze
flutter test
```

If an older development database contains string amounts, clear the debug app's storage on Android or delete the development app on iOS and install it again. This resets saved rules, transaction records, and mailbox connections for the development app.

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

### App diagnostics

Look for lines beginning with `Cointrail DEBUG`, `Cointrail INFO`, or `Cointrail ERROR`. Debug builds include extra detail and short stack traces. Info and error events are also available in other builds. Capture and sync events include aggregate counts and timings. Native storage failures use the `CointrailStorage` tag on Android and the `CointrailStorage` category in macOS Console for iOS. Diagnostics use the platform log stream, with no separate app log file.

```sh
adb -s <device-id> logcat -s CointrailSync:I flutter:I CointrailStorage:E
```

For automatic Android sync, `CointrailSync` logs scheduling requests, whether an app or scheduled request started or joined a run, and retry decisions. `sync.worker_completed` reports mailbox counts, recent-sync skips, failures, and duration. In a debug build, look for `sync.headers_fetched`, `sync.inbox_indexed`, and `inbox.cached_page_loaded` to trace header downloads and Inbox updates. These events contain aggregate counts and timings.

In a debug build, run **Scan mailbox** and filter for `capture.rule_evaluated` and `capture.message_outcome`. These events include the email sender, subject, and sent date when available. They report attempted rules and explain whether the email was saved, already saved, skipped, or failed. They omit message bodies and captured transaction values.

In a debug build, tap **Test rules** and filter for `rules.test_`. Each test run gets a `run` number. The `ruleId` matches the permanent ID shown on the **Edit rule** page, and `ruleName` shows the rule's current name. A failed template block reports the expected literal text from the saved rule or the expected field name, nearby field labels, and the email line reached by the matching prefix. The trace also reports rejected fields, invalid timestamps, timestamp fallbacks, and the final result for each rule.
