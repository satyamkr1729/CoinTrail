# Cointrail

Standalone Flutter test app for turning bank and wallet emails into structured transaction records. The project includes Android and iOS targets.

## Try the rule workflow

1. From the **App menu**, open **Email rules** and select **Create & test rules**. In the Inbox, open a bank or wallet receipt to preview its email.
2. Select **Create rule** in the email preview and choose **Debit** or **Credit**. Long-press to label the amount, selecting just the number, such as `1,250.50` from `INR 1,250.50`. You can label a merchant, payment instrument, or description in the email or enter one under **Optional Label value**. Transactions without a merchant show **Not Available**. Mark changing text such as a reference number as **Ignore text**.
3. Save the rule to return to **Email rules**. To check what it extracts, open the Inbox again with **Create & test rules**, open another receipt, and choose **Test rules**. **Save transaction** writes one record to SQLite per matching email.

Search **Email rules** by name to find a rule. Use **Edit** on a rule to open its stored email and change its labels or ignored text.

**Transaction date** and **Transaction time** are optional labels. An invalid selection shows a warning on its label. A valid transaction date with a missing or invalid time saves at midnight in the device's time zone. A valid time with a missing or invalid date uses the email's sent calendar date in its original offset. If both values are missing or invalid, Cointrail uses the email's sent timestamp. Cointrail reads ambiguous numeric dates as day-first. A valid transaction time uses its explicit offset when supplied and the device's time zone otherwise.

## Scan mailboxes and view transactions

In **Email rules**, choose **Scan mailbox**, select a connected mailbox and up to 31 days of email dates in the device's time zone, and start the scan. Both the first and last dates are included. Gmail uses the date it received an email, and other providers use the sent date. Progress and a **Cancel** button appear below **Scan mailbox**. You can keep using the app, but actions that contact a mailbox stay disabled until the scan ends. Cointrail then reports how many entries were added. Gmail scans are spaced out to stay within Google's request limit, so a scan with hundreds of emails can take several minutes. A scan stops if the app closes. Entries it already saved are kept. Rules can assign a different transaction date from the email body. Entries outside the current date filter stay hidden until you change it. Repeating a scan preserves existing entries and saves any missing matches.

**Transactions** is the home screen. Filter by date with **Current month** (the default), **Last month**, **Current year**, or **Date range**, and search by description or merchant. Open the filter sheet from the search box to select a direction, categories, or payment modes. Tap the checkmark to apply your choices. Tap **Clear filters** to reset the sheet filters immediately and return to the list. The **Money in** and **Total Spends** cards reflect the matching transactions. Entries are grouped by device-local date, and the total beside each date sums its listed debits. Amounts are stored as exact hundredths and displayed to two decimal places. Tap a transaction to view its details or use the floating **Add transaction** button to enter one manually.

To delete transactions, long-press one, tap any others you want to include, and choose **Delete** in the floating bar. You can also tap a transaction to view it, tap the edit button, and choose **Delete transaction**. Deleting removes only the local record, and you can capture it again from its email.

## Connect a mailbox

Open **Mailboxes** from the **App menu** and tap the plus button (**Add mailbox**) to connect an account. You can also add one from the Inbox or choose **Connect mailbox** on **Transactions** when no mailbox is connected. Cointrail only reads the inbox.

- **Gmail** opens Google sign-in and uses the Gmail API with read-only access. Android needs up-to-date Google Play services. Development builds need the [Gmail sign-in setup](#gmail-sign-in-setup).
- **Outlook** opens Microsoft sign-in in the browser and uses Microsoft Graph with read-only mail access. It supports personal Microsoft accounts with an Outlook.com Inbox, not work or school accounts. Development builds need the [Outlook sign-in setup](#outlook-sign-in-setup).
- **Other** connects over IMAP with implicit TLS. Enter the IMAP server, TLS port (usually 993), username, and password or provider-issued app password. This form rejects Gmail's IMAP servers, and providers that only allow OAuth sign-in are not supported.

IMAP passwords are stored in Android Keystore-backed storage or iOS Keychain. Google Play services manages Gmail access on Android, and iOS keeps the Gmail authorization in Keychain. For Outlook, Microsoft's sign-in library (MSAL) keeps tokens in app-private encrypted storage on Android and in Keychain on iOS. Rules and saved transactions stay in the app's local SQLite database.

Tap a mailbox card to open its Inbox. Use **Disconnect** to remove the saved sign-in, or **Reload** to update that mailbox from its saved sync checkpoint, apply your rules, and save matching transactions. Automatic capture also covers mail received after you connect. If you connect a mailbox before saving any rules, the first rule picks up mail received since connection. Use **Scan mailbox** for older mail. A scan waits for any active reload to finish.

To sync every connected mailbox at once, tap the reload button at the top of **Transactions**. On iOS, IMAP mailboxes sync this way only after you save an email rule.

If a mailbox's sign-in stops working, **Transactions** and the Inbox show a banner with **Reconnect**. On Android, a background check also posts one notification per incident if notifications are allowed. Reconnecting resumes from the saved checkpoint, while disconnecting and adding the mailbox again starts a new one. Disconnecting Gmail does not revoke Cointrail's access to your Google Account. You can remove it in your [Google Account connections](https://myaccount.google.com/connections). Disconnecting Outlook removes the account and its tokens from this device, but Microsoft still lists Cointrail as an approved app until you remove it in your [Microsoft account permissions](https://account.live.com/consent/Manage).

In the Inbox, you can switch or disconnect mailboxes, search and page through messages, and use **Refresh inbox** to reload the list and request a sync. On Android, Cointrail also requests a sync on launch and resume. WorkManager schedules a background check every 15 minutes when a network is available. Android decides when a scheduled check can run. The Inbox displays cached headers from the last successful check, including emails that produced no transaction. For each mailbox, the cache holds the IDs of all Inbox messages and up to 1,000 headers. Cointrail loads other headers when you open their page, and the mail server handles searches. A search can cover up to 31 days of email dates, or all dates when you don't choose any. Gmail matches whole words in the subject, so "pay" doesn't find "payment". On iOS, live sync checks about every five minutes while the app is active, as well as on launch, resume, and refresh.

Cointrail compares new messages with rules for that sender and saves the first matching rule with the most fixed text. If two rules have equal amounts of fixed text, a stable rule ID breaks the tie. Each captured transaction's primary key is a SHA-256 hash, taken from the raw message for Gmail and IMAP and from the mailbox ID and message ID for Outlook. The prototype limits individual messages to 10 MiB.

## Development setup

The project was created with Flutter 3.50.4 (Dart 3.14.4). Install Flutter and the Android SDK, and make sure the Flutter and Android toolchain checks pass in `flutter doctor -v`.

From the project directory, install dependencies and verify the code.

```sh
flutter pub get
flutter analyze
flutter test
```

If an older development database contains string amounts, clear the debug app's storage on Android or delete the development app on iOS and install it again. This resets saved rules, transaction records, and mailbox connections for the development app.

Mailbox connections from builds without Gmail sign-in are not converted. Disconnect every mailbox in the old build before installing this one, then add them again. Transactions, rules, and settings stay.

### Gmail sign-in setup

Set up a Google Cloud project before connecting Gmail in a development build.

1. Enable the [Gmail API](https://console.cloud.google.com/apis/library/gmail.googleapis.com).
2. Configure the OAuth consent screen, add the `https://www.googleapis.com/auth/gmail.readonly` scope, and add each Google account you will connect as a test user.
3. For Android, create an Android OAuth client with the package name `com.example.cointrail` and the SHA-1 fingerprint of the key that signs your build. The Android code needs no client ID. Debug and release builds currently use the debug key, which is specific to each machine. Print its fingerprint with `keytool`.

   ```sh
   keytool -list -v -keystore ~/.android/debug.keystore -alias androiddebugkey -storepass android
   ```

4. For iOS, create an iOS OAuth client with the bundle ID `com.example.cointrail`. Add its client ID and reversed client ID to `ios/Flutter/GmailOAuth.local.xcconfig`, which Git ignores, and rebuild the app.

   ```xcconfig
   COINTRAIL_GOOGLE_CLIENT_ID = <id>.apps.googleusercontent.com
   COINTRAIL_GOOGLE_REDIRECT_SCHEME = com.googleusercontent.apps.<id>
   ```

While the consent screen is in testing mode, authorizations expire after 7 days and the mailbox needs reconnecting. `gmail.readonly` is a restricted scope, so a public release requires Google's verification.

### Outlook sign-in setup

Create a [Microsoft Entra app registration](https://learn.microsoft.com/en-us/entra/identity-platform/quickstart-register-app) with **Personal accounts only** as the supported account type. Add the delegated Microsoft Graph permissions `Mail.Read` and `User.Read`, and copy the application's client ID. A local development build uses the same browser sign-in flow as a distributed build.

1. Under **Authentication**, add an **Android** platform for `com.example.cointrail` with the Base64-encoded SHA-1 hash of the certificate signing your build. For the standard local debug key, run this command.

   ```sh
   keytool -exportcert -alias androiddebugkey -keystore ~/.android/debug.keystore -storepass android | openssl sha1 -binary | openssl base64
   ```

   Add the application client ID and the same Base64 hash to `android/local.properties` and rebuild. Register the corresponding hash when you change signing keys.

   ```properties
   cointrail.outlook.clientId=<application-client-ID>
   cointrail.outlook.signatureHash=<Base64-SHA-1-signature-hash>
   ```

2. Add an **iOS** platform for the bundle ID `com.example.cointrail`. Its redirect URI is `msauth.com.example.cointrail://auth`. Add the client ID to `ios/Flutter/OutlookOAuth.local.xcconfig` and rebuild. Git ignores both local configuration files.

   ```xcconfig
   COINTRAIL_OUTLOOK_CLIENT_ID = <application-client-ID>
   ```

Without these values the app still builds, and choosing **Outlook** reports that sign-in is not configured.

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
adb -s <device-id> logcat -s CointrailSync:I flutter:I CointrailStorage:E CointrailGmailAuth:D CointrailOutlookAuth:D
```

For automatic Android sync, `CointrailSync` logs scheduling requests, whether an app or scheduled request started or joined a run, and retry decisions. `sync.worker_completed` reports mailbox counts, recent-sync skips, mailboxes that need reconnecting, failures, and duration. In a debug build, look for `mailbox.headers_fetched`, `sync.inbox_indexed`, and `inbox.cached_page_loaded` to trace header downloads and Inbox updates. These events contain aggregate counts and timings.

For Gmail, `mailbox.gmail_authorized` confirms a connection or reconnection, and `gmail.history_rebuilt` reports a recovery after Google no longer has the saved history. `gmail.request_failed` and `gmail.api_failed` report connection and API errors, and `rateLimited` shows whether Gmail's request limit caused the failure. Debug builds add `gmail.quota_wait`, which reports a pause to stay within that limit, `gmail.reconnect_scheduled`, which reports a retry after a dropped connection, `gmail.request_completed`, `gmail.batch_read`, `gmail.history_read`, `gmail.messages_listed`, and `gmail.access_renewed`. Native sign-in events, including `gmail.auth_failed`, use the `CointrailGmailAuth` tag on Android and category on iOS.

For Outlook, `mailbox.outlook_authorized` confirms a connection or reconnection, and `outlook.delta_rebuilt` reports a recovery after Microsoft no longer accepts the saved sync position. `outlook.request_failed` and `outlook.api_failed` report connection and API errors. `outlook.message_failed` reports an email that could not be downloaded, and `outlook.messages_deferred` counts those the next sync will retry. Debug builds add `outlook.request_completed`, `outlook.delta_read`, `outlook.messages_listed`, and `outlook.search_completed`. Native sign-in events, including `outlook.auth_failed`, use the `CointrailOutlookAuth` tag on Android and category on iOS.

To trace reconnects on Android, look for `sync.mailbox_reconnect_required` and `sync.reconnect_notification_posted`. On both platforms, `mailbox.reconnect_failed` reports a failed Gmail or Outlook reconnection and names the provider. `mailbox.connect_failed` covers failures when adding any mailbox and when reconnecting an IMAP mailbox from the form.

In a debug build, run **Scan mailbox** and filter for `capture.rule_evaluated` and `capture.message_outcome`. These events include the email sender, subject, and sent date when available. They report attempted rules and explain whether the email was saved, already saved, skipped, or failed. They omit message bodies and captured transaction values. Outlook scans don't write these per-email events, but `capture.completed` still reports the totals.

In a debug build, tap **Test rules** and filter for `rules.test_`. Each test run gets a `run` number. The `ruleId` matches the permanent ID shown on the **Edit rule** page, and `ruleName` shows the rule's current name. A failed template block reports the expected literal text from the saved rule or the expected field name, nearby field labels, and the email line reached by the matching prefix. The trace also reports rejected fields, invalid timestamps, timestamp fallbacks, and the final result for each rule.
