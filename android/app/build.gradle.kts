import java.net.URLEncoder
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val localProperties = Properties().apply {
    rootProject.file("local.properties").takeIf { it.isFile }
        ?.inputStream()?.use { load(it) }
}
val cointrailPackageName = "com.example.cointrail"
val outlookClientId = localProperties.getProperty("cointrail.outlook.clientId", "").trim()
val outlookSignatureHash = localProperties.getProperty("cointrail.outlook.signatureHash", "").trim()
val outlookConfigured = outlookClientId.matches(
    Regex("[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}"),
) && outlookSignatureHash.matches(Regex("[A-Za-z0-9+/]{27}="))
val outlookRedirectPath = if (outlookConfigured) outlookSignatureHash else "unconfigured"
val outlookResources = layout.buildDirectory.dir("generated/outlook-auth/res")
val generateOutlookAuth = tasks.register("generateOutlookAuth") {
    inputs.property("clientId", outlookClientId)
    inputs.property("signatureHash", outlookSignatureHash)
    outputs.dir(outlookResources)
    doLast {
        val clientId = if (outlookConfigured) outlookClientId else "00000000-0000-0000-0000-000000000000"
        val signature = URLEncoder.encode(outlookRedirectPath, "UTF-8")
        val config = outlookResources.get().file("raw/outlook_auth.json").asFile
        config.parentFile.mkdirs()
        config.writeText(
            """
            {
              "client_id": "$clientId",
              "redirect_uri": "msauth://$cointrailPackageName/$signature",
              "account_mode": "MULTIPLE",
              "authorization_user_agent": "BROWSER",
              "broker_redirect_uri_registered": false,
              "logging": {"pii_enabled": false, "logcat_enabled": false},
              "authorities": [{
                "type": "AAD",
                "audience": {"type": "PersonalMicrosoftAccount"},
                "default": true
              }]
            }
            """.trimIndent(),
        )
    }
}

android {
    namespace = cointrailPackageName
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    buildFeatures {
        resValues = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = cointrailPackageName
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["outlookRedirectPath"] = "/$outlookRedirectPath"
        resValue("bool", "cointrail_outlook_configured", outlookConfigured.toString())
    }

    sourceSets.getByName("main").res.srcDir(outlookResources.get().asFile)

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation("androidx.work:work-runtime:2.11.0")
    implementation("com.google.android.gms:play-services-auth:21.5.1")
    implementation("com.microsoft.identity.client:msal:8.6.0")
}

tasks.named("preBuild") { dependsOn(generateOutlookAuth) }

flutter {
    source = "../.."
}
