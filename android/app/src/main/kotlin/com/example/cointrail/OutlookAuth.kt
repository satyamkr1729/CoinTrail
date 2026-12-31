package com.example.cointrail

import android.app.Activity
import android.content.Context
import android.util.Log
import com.microsoft.identity.client.AcquireTokenParameters
import com.microsoft.identity.client.AcquireTokenSilentParameters
import com.microsoft.identity.client.AuthenticationCallback
import com.microsoft.identity.client.IAuthenticationResult
import com.microsoft.identity.client.IMultipleAccountPublicClientApplication
import com.microsoft.identity.client.Prompt
import com.microsoft.identity.client.PublicClientApplication
import com.microsoft.identity.client.exception.MsalDeclinedScopeException
import com.microsoft.identity.client.exception.MsalException
import com.microsoft.identity.client.exception.MsalUiRequiredException
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

internal class OutlookAuth(private val context: Context, private val activity: Activity?) {
    private class AuthFailure(val code: String) : Exception()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var authorizing = false

    fun close() = scope.cancel()

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        val operation = call.method
        if (operation !in setOf("authorize", "accessToken", "removeAuthorization")) {
            result.notImplemented()
            return
        }
        val interactive = operation == "authorize"
        scope.launch {
            try {
                if (!context.resources.getBoolean(R.bool.cointrail_outlook_configured)) {
                    if (operation == "removeAuthorization") {
                        Log.i(TAG, "outlook.authorization_removal_skipped reason=unconfigured")
                        result.success(null)
                        return@launch
                    }
                    throw AuthFailure("unconfigured")
                }
                val response = if (interactive) {
                    authorize(call.argument<String>("email"))
                } else {
                    val id = call.argument<String>("authorizationId")?.takeIf(String::isNotBlank)
                        ?: throw AuthFailure("reauthorization_required")
                    withContext(Dispatchers.IO) {
                        val client = application(context)
                        val account = client.getAccount(id)
                        if (operation == "removeAuthorization") {
                            if (account != null && !client.removeAccount(account)) {
                                throw AuthFailure("auth_failed")
                            }
                            Log.i(TAG, "outlook.authorization_removed")
                            null
                        } else {
                            if (account == null) throw AuthFailure("reauthorization_required")
                            val refresh = call.argument<String>("rejectedToken") != null
                            Log.d(TAG, "outlook.silent_token_requested refresh=$refresh")
                            val parameters = AcquireTokenSilentParameters.Builder()
                                .forAccount(account)
                                .withScopes(SCOPES)
                                .fromAuthority(AUTHORITY)
                                .forceRefresh(refresh)
                                .build()
                            val token = client.acquireTokenSilent(parameters)
                            requireMailScopes(token)
                            token.accessToken
                        }
                    }
                }
                result.success(response)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                val code = failureCode(error, interactive)
                Log.e(TAG, "outlook.auth_failed operation=$operation code=$code type=${error.javaClass.simpleName}")
                result.error(code, "Outlook sign-in could not finish.", null)
            }
        }
    }

    private suspend fun authorize(email: String?): Map<String, String>? {
        val presenter = activity?.takeUnless { it.isFinishing || it.isDestroyed }
            ?: throw AuthFailure("unavailable")
        if (authorizing) throw AuthFailure("auth_failed")
        authorizing = true
        try {
            val client = withContext(Dispatchers.IO) { application(context) }
            Log.d(TAG, "outlook.browser_sign_in_requested")
            val token = suspendCancellableCoroutine<IAuthenticationResult?> { continuation ->
                val parameters = AcquireTokenParameters.Builder()
                    .startAuthorizationFromActivity(presenter)
                    .fromAuthority(AUTHORITY)
                    .withScopes(SCOPES)
                    .withPrompt(Prompt.SELECT_ACCOUNT)
                    .withLoginHint(email)
                    .withCallback(object : AuthenticationCallback {
                        override fun onSuccess(result: IAuthenticationResult) {
                            if (continuation.isActive) continuation.resume(result)
                        }

                        override fun onError(error: MsalException) {
                            if (continuation.isActive) continuation.resumeWithException(error)
                        }

                        override fun onCancel() {
                            if (continuation.isActive) continuation.resume(null)
                        }
                    })
                    .build()
                client.acquireToken(parameters)
            }
            if (token == null) {
                Log.i(TAG, "outlook.browser_sign_in_cancelled")
                return null
            }
            requireMailScopes(token)
            Log.i(TAG, "outlook.browser_sign_in_completed")
            return mapOf("accessToken" to token.accessToken, "authorizationId" to token.account.id)
        } finally {
            authorizing = false
        }
    }

    private fun requireMailScopes(token: IAuthenticationResult) {
        val granted = token.scope.map { it.substringAfterLast('/').lowercase() }.toSet()
        if (!granted.containsAll(REQUIRED_SCOPES)) throw AuthFailure("permission_declined")
    }

    private fun failureCode(error: Exception, interactive: Boolean): String = when {
        error is AuthFailure -> error.code
        error is MsalDeclinedScopeException -> "permission_declined"
        error is MsalUiRequiredException && !interactive -> "reauthorization_required"
        error is MsalException && interactive -> when {
            error.message.orEmpty().contains("AADSTS50020") -> "unsupported_account"
            error.errorCode in setOf("access_denied", "consent_required", "user_declined_consent") -> "permission_declined"
            else -> "auth_failed"
        }
        else -> "auth_failed"
    }

    private companion object {
        const val TAG = "CointrailOutlookAuth"
        const val AUTHORITY = "https://login.microsoftonline.com/consumers"
        val SCOPES = listOf("https://graph.microsoft.com/Mail.Read", "https://graph.microsoft.com/User.Read")
        val REQUIRED_SCOPES = setOf("mail.read", "user.read")

        private val applicationLock = Mutex()
        private var sharedApplication: IMultipleAccountPublicClientApplication? = null

        suspend fun application(context: Context): IMultipleAccountPublicClientApplication =
            applicationLock.withLock {
                sharedApplication ?: PublicClientApplication.createMultipleAccountPublicClientApplication(
                    context.applicationContext,
                    R.raw.outlook_auth,
                ).also { sharedApplication = it }
            }
    }
}
