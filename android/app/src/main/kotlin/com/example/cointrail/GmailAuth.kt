package com.example.cointrail

import android.accounts.Account
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.util.Log
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.ClearTokenRequest
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.CommonStatusCodes
import com.google.android.gms.common.api.Scope
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal class GmailAuth(private val context: Context, private val activity: Activity?) {
    private var interactive: MethodChannel.Result? = null
    private var closed = false

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "authorize" -> authorize(call.argument("email"), result)
            "accessToken" -> accessToken(call.argument("email"), call.argument("rejectedToken"), result)
            "discardAuthorization" -> discard(call.argument("rejectedToken"), result)
            "saveAuthorization", "removeAuthorization" -> result.success(null)
            else -> result.notImplemented()
        }
    }

    @Suppress("DEPRECATION")
    private fun authorize(email: String?, result: MethodChannel.Result) {
        val host = activity
        if (host == null || host.isFinishing || host.isDestroyed || interactive != null) {
            return fail(result, "authorize", "unavailable", "Open Cointrail to sign in to Gmail.")
        }
        if (!playServicesAvailable(result, "authorize")) return
        Log.d(TAG, "gmail.auth_requested interactive=true")
        interactive = result
        try {
            Identity.getAuthorizationClient(host).authorize(request(email))
                .addOnSuccessListener { authorization ->
                    if (closed) return@addOnSuccessListener
                    val resolution = authorization.pendingIntent
                    if (resolution == null) {
                        completeInteractive(authorization)
                    } else {
                        try {
                            host.startIntentSenderForResult(
                                resolution.intentSender, REQUEST_CODE, null, 0, 0, 0,
                            )
                        } catch (error: Exception) {
                            failInteractive(error)
                        }
                    }
                }
                .addOnFailureListener(::failInteractive)
                .addOnCanceledListener { cancelInteractive() }
        } catch (error: Exception) {
            failInteractive(error)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE) return false
        if (interactive == null || closed) {
            Log.e(TAG, "gmail.auth_result_dropped reason=no_pending_request")
            return true
        }
        if (data == null) {
            if (resultCode == Activity.RESULT_CANCELED) {
                cancelInteractive()
            } else {
                failInteractive(IllegalStateException("Missing authorization result"))
            }
            return true
        }
        try {
            completeInteractive(Identity.getAuthorizationClient(context).getAuthorizationResultFromIntent(data))
        } catch (error: Exception) {
            failInteractive(error)
        }
        return true
    }

    fun close() {
        if (interactive != null) Log.i(TAG, "gmail.auth_abandoned reason=activity_closed")
        closed = true
        interactive = null
    }

    private fun completeInteractive(authorization: AuthorizationResult) {
        val result = interactive ?: return
        interactive = null
        if (GMAIL_SCOPE !in authorization.grantedScopes) {
            fail(result, "authorize", "permission_declined", "Allow Cointrail to read Gmail to connect this mailbox.")
            return
        }
        val token = grantedToken(authorization)
        if (token == null) {
            fail(result, "authorize", "auth_failed", "Google could not authorize this Gmail mailbox.")
            return
        }
        Log.i(TAG, "gmail.authorized")
        result.success(mapOf("accessToken" to token))
    }

    private fun failInteractive(error: Exception) {
        val result = interactive ?: return
        interactive = null
        apiFailure(result, "authorize", error)
    }

    private fun cancelInteractive() {
        val result = interactive ?: return
        interactive = null
        fail(result, "authorize", "canceled", "Gmail sign-in was canceled.")
    }

    private fun accessToken(email: String?, rejectedToken: String?, result: MethodChannel.Result) {
        if (email.isNullOrBlank()) {
            return fail(result, "access_token", "reauthorization_required", "Reconnect this Gmail mailbox.")
        }
        if (!playServicesAvailable(result, "access_token")) return
        Log.d(TAG, "gmail.auth_requested interactive=false refresh=${rejectedToken != null}")
        if (rejectedToken == null) {
            requestToken(email, result)
        } else {
            clearToken(rejectedToken, "access_token", result) { requestToken(email, result) }
        }
    }

    private fun requestToken(email: String, result: MethodChannel.Result) {
        try {
            Identity.getAuthorizationClient(context).authorize(request(email))
                .addOnSuccessListener { authorization ->
                    if (closed) return@addOnSuccessListener
                    val token = grantedToken(authorization)
                    if (token == null) {
                        fail(result, "access_token", "reauthorization_required", "Reconnect this Gmail mailbox.")
                    } else {
                        result.success(token)
                    }
                }
                .addOnFailureListener { error -> apiFailure(result, "access_token", error) }
                .addOnCanceledListener { fail(result, "access_token", "transient", "Could not reach Google right now.") }
        } catch (error: Exception) {
            apiFailure(result, "access_token", error)
        }
    }

    private fun discard(rejectedToken: String?, result: MethodChannel.Result) {
        if (rejectedToken == null) return result.success(null)
        clearToken(rejectedToken, "discard", result) {
            Log.i(TAG, "gmail.rejected_token_discarded")
            result.success(null)
        }
    }

    private fun clearToken(token: String, operation: String, result: MethodChannel.Result, onCleared: () -> Unit) {
        Log.d(TAG, "gmail.token_clear_requested operation=$operation")
        try {
            Identity.getAuthorizationClient(context)
                .clearToken(ClearTokenRequest.builder().setToken(token).build())
                .addOnSuccessListener { if (!closed) onCleared() }
                .addOnFailureListener { error -> apiFailure(result, operation, error) }
                .addOnCanceledListener { fail(result, operation, "transient", "Could not reach Google right now.") }
        } catch (error: Exception) {
            apiFailure(result, operation, error)
        }
    }

    private fun request(email: String?): AuthorizationRequest {
        val request = AuthorizationRequest.builder().setRequestedScopes(listOf(Scope(GMAIL_SCOPE)))
        if (email == null) {
            request.setPrompt(AuthorizationRequest.Prompt.SELECT_ACCOUNT)
        } else {
            request.setAccount(Account(email, "com.google"))
        }
        return request.build()
    }

    private fun grantedToken(authorization: AuthorizationResult): String? =
        authorization.accessToken?.takeIf {
            !authorization.hasResolution() && GMAIL_SCOPE in authorization.grantedScopes
        }

    private fun playServicesAvailable(result: MethodChannel.Result, operation: String): Boolean {
        val status = GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(context)
        if (status == ConnectionResult.SUCCESS) return true
        val code = if (status == ConnectionResult.SERVICE_UPDATING) "transient" else "unavailable"
        fail(result, operation, code, "Gmail access requires up-to-date Google Play services.", status)
        return false
    }

    private fun apiFailure(result: MethodChannel.Result, operation: String, error: Exception) {
        val status = (error as? ApiException)?.statusCode
        val (code, message) = when (status) {
            CommonStatusCodes.CANCELED -> if (operation == "authorize") {
                "canceled" to "Gmail sign-in was canceled."
            } else {
                "transient" to "Could not reach Google right now."
            }
            CommonStatusCodes.SIGN_IN_REQUIRED, CommonStatusCodes.INVALID_ACCOUNT,
            CommonStatusCodes.RESOLUTION_REQUIRED ->
                "reauthorization_required" to "Reconnect this Gmail mailbox."
            CommonStatusCodes.DEVELOPER_ERROR ->
                "unconfigured" to "Gmail sign-in is not configured for this build."
            CommonStatusCodes.NETWORK_ERROR, CommonStatusCodes.TIMEOUT,
            CommonStatusCodes.INTERRUPTED, CommonStatusCodes.INTERNAL_ERROR,
            CommonStatusCodes.API_NOT_CONNECTED -> "transient" to "Could not reach Google right now."
            else -> "auth_failed" to "Google could not authorize this Gmail mailbox."
        }
        fail(result, operation, code, message, status)
    }

    private fun fail(result: MethodChannel.Result, operation: String, code: String, message: String, status: Int? = null) {
        if (closed) return
        if (code == "canceled") {
            Log.d(TAG, "gmail.auth_canceled status=${status ?: "unknown"}")
        } else {
            Log.e(TAG, "gmail.auth_failed operation=$operation code=$code status=${status ?: "unknown"}")
        }
        result.error(code, message, null)
    }

    private companion object {
        const val TAG = "CointrailGmailAuth"
        const val REQUEST_CODE = 9302
        const val GMAIL_SCOPE = "https://www.googleapis.com/auth/gmail.readonly"
    }
}
