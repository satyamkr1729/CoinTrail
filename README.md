# Cointrail

Flutter application targeting Android. The starter counter screen and widget test provide a way to verify the development setup.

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
