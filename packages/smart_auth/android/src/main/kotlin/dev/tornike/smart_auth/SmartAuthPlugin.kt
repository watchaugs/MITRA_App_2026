package dev.tornike.smart_auth

import android.app.Activity
import android.app.Activity.RESULT_CANCELED
import android.app.Activity.RESULT_OK
import android.content.*
import android.Manifest
import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.core.app.ActivityCompat.startIntentSenderForResult
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.google.android.gms.auth.api.identity.GetPhoneNumberHintIntentRequest
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.auth.api.phone.SmsRetriever
import com.google.android.gms.common.api.CommonStatusCodes
import com.google.android.gms.common.api.Status
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import kotlinx.coroutines.suspendCancellableCoroutine


/** SmartAuthPlugin */
class SmartAuthPlugin : FlutterPlugin, ActivityAware, PluginRegistry.ActivityResultListener,
    SmartAuthApi {
    private lateinit var mContext: Context
    private lateinit var credentialManager: CredentialManagerHelper
    private val mainHandler = Handler(Looper.getMainLooper())
    private var mActivity: Activity? = null
    private var mBinding: ActivityPluginBinding? = null
    private var pendingSmsResult: ((Result<String>) -> Unit)? = null
    private var pendingHintResult: ((Result<String>) -> Unit)? = null
    private var smsReceiver: SmsBroadcastReceiver? = null
    private var consentReceiver: ConsentBroadcastReceiver? = null

    // MITRA: the SMS consent pop-up, held while MITRA is in the background.
    private var pendingConsentIntent: Intent? = null
    private var pendingConsentAt = 0L
    private var activityResumed = false
    private var watchedApp: Application? = null
    private var lifecycleCallbacks: Application.ActivityLifecycleCallbacks? = null
    private var noticeChannel: MethodChannel? = null
    private var noticeTitle = "MITRA: your OTP has arrived"
    private var noticeBody = "Tap to open MITRA and fill in the code."

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        mContext = flutterPluginBinding.applicationContext
        credentialManager = CredentialManagerHelper(mContext)
        SmartAuthApi.setUp(flutterPluginBinding.binaryMessenger, this)
        noticeChannel = MethodChannel(flutterPluginBinding.binaryMessenger, NOTICE_METHOD_CHANNEL)
            .also { channel ->
                channel.setMethodCallHandler { call, result ->
                    if (call.method == "setTexts") {
                        call.argument<String>("title")?.takeIf { it.isNotBlank() }
                            ?.let { noticeTitle = it }
                        call.argument<String>("body")?.takeIf { it.isNotBlank() }
                            ?.let { noticeBody = it }
                        result.success(null)
                    } else {
                        result.notImplemented()
                    }
                }
            }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        SmartAuthApi.setUp(binding.binaryMessenger, null)
        noticeChannel?.setMethodCallHandler(null)
        noticeChannel = null
        dispose()
    }

    override fun onDetachedFromActivity() {
        detachActivity()
    }

    override fun onDetachedFromActivityForConfigChanges() {
        detachActivity()
    }


    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        mActivity = binding.activity
        mBinding = binding
        binding.addActivityResultListener(this)
        watchActivity(binding.activity)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        mActivity = binding.activity
        mBinding = binding
        binding.addActivityResultListener(this)
        watchActivity(binding.activity)
    }


    override fun onActivityResult(
        requestCode: Int, resultCode: Int, data: Intent?
    ): Boolean {
        when (requestCode) {
            PHONE_NUMBER_HINT_REQUEST -> onPhoneNumberHintRequest(resultCode, data)
            USER_CONSENT_REQUEST -> onSmsConsentRequest(resultCode, data)
        }
        return true
    }

    override fun getAppSignature(): String {
        val signatures = AppSignatureHelper(mContext).getAppSignatures()
        return signatures.getOrNull(0) ?: ""
    }


    override suspend fun getSmsWithRetrieverApi(): String = suspendCancellableCoroutine { cont ->
        cancelPendingSmsRequest()
        pendingSmsResult = { cont.resumeWith(it) }
        cont.invokeOnCancellation {
            consumeSmsResult()
            unregisterSmsReceiver()
        }
        smsReceiver = SmsBroadcastReceiver()
        val intentFilter = IntentFilter(SmsRetriever.SMS_RETRIEVED_ACTION)
        ContextCompat.registerReceiver(
            mContext,
            smsReceiver,
            intentFilter,
            SmsRetriever.SEND_PERMISSION,
            null,
            ContextCompat.RECEIVER_EXPORTED
        )
        SmsRetriever.getClient(mContext).startSmsRetriever()
    }

    override suspend fun getSmsWithUserConsentApi(phoneNumber: String?): String =
        suspendCancellableCoroutine { cont ->
        cancelPendingSmsRequest()
        pendingSmsResult = { cont.resumeWith(it) }
        cont.invokeOnCancellation {
            consumeSmsResult()
            unregisterConsentReceiver()
        }
        consentReceiver = ConsentBroadcastReceiver()
        val intentFilter = IntentFilter(SmsRetriever.SMS_RETRIEVED_ACTION)
        ContextCompat.registerReceiver(
            mContext,
            consentReceiver,
            intentFilter,
            SmsRetriever.SEND_PERMISSION,
            null,
            ContextCompat.RECEIVER_EXPORTED
        )
        SmsRetriever.getClient(mContext).startSmsUserConsent(phoneNumber)
    }


    // The SMS calls are suspend functions, which start on a later main thread
    // tick. Queue the removal behind them, otherwise a call made right before
    // it would start after the removal and never finish.
    override fun removeSmsRetrieverListener() {
        mainHandler.post {
            if (smsReceiver != null) {
                cancelPendingSmsRequest()
            }
        }
    }

    override fun removeUserConsentListener() {
        mainHandler.post {
            if (consentReceiver != null) {
                cancelPendingSmsRequest()
            }
        }
    }


    override suspend fun requestPhoneNumberHint(): String = suspendCancellableCoroutine { cont ->
        val activity = mActivity
        if (activity == null) {
            cont.resumeWith(
                Result.failure(
                    FlutterError(
                        "NO_ACTIVITY",
                        "Phone number hint requires a foreground activity.",
                        null
                    )
                )
            )
            return@suspendCancellableCoroutine
        }
        ignoreIllegalState { consumeHintResult()?.invoke(Result.failure(hintCanceledError())) }
        pendingHintResult = { cont.resumeWith(it) }
        cont.invokeOnCancellation {
            consumeHintResult()
        }
        val hintRequest = GetPhoneNumberHintIntentRequest.builder().build()

        val signInClient = Identity.getSignInClient(mContext)
        signInClient.getPhoneNumberHintIntent(hintRequest).addOnSuccessListener { pendingIntent ->
            val currentActivity = mActivity
            if (currentActivity != null) {
                try {
                    startIntentSenderForResult(
                        currentActivity,
                        pendingIntent.intentSender,
                        PHONE_NUMBER_HINT_REQUEST,
                        null,
                        0,
                        0,
                        0,
                        null
                    )
                } catch (e: Exception) {
                    val message = "Failed to start phone number hint intent: ${e.message}"
                    Log.e(PLUGIN_TAG, message)
                    consumeHintResult()?.invoke(Result.failure(Exception(message)))
                }
            } else {
                val message = "Activity was detached before launching phone number hint intent."
                Log.e(PLUGIN_TAG, message)
                consumeHintResult()?.invoke(
                    Result.failure(
                        FlutterError(
                            "NO_ACTIVITY",
                            message,
                            null
                        )
                    )
                )
            }
        }.addOnFailureListener { exception ->
            val message = "Failed to get phone number hint intent: ${exception.message}"
            Log.e(PLUGIN_TAG, message)
            consumeHintResult()?.invoke(Result.failure(Exception(message)))
        }
    }

    override suspend fun getCredential(
        request: SmartAuthGetCredentialRequest
    ): SmartAuthCredential = credentialManager.getCredential(mActivity, request)

    override suspend fun createCredential(
        request: SmartAuthCreateCredentialRequest
    ): SmartAuthCreateCredentialResponse = credentialManager.createCredential(mActivity, request)

    override suspend fun prepareGetCredential(
        request: SmartAuthGetCredentialRequest
    ): SmartAuthPreparedCredential = credentialManager.prepareGetCredential(request)

    override suspend fun getPreparedCredential(): SmartAuthCredential =
        credentialManager.getPreparedCredential(mActivity)

    override suspend fun clearCredentialState() = credentialManager.clearCredentialState()

    private fun consumeSmsResult(): ((Result<String>) -> Unit)? {
        val result = pendingSmsResult
        pendingSmsResult = null
        return result
    }

    private fun consumeHintResult(): ((Result<String>) -> Unit)? {
        val result = pendingHintResult
        pendingHintResult = null
        return result
    }

    /** Stops listening and finishes a waiting SMS call, so its Future doesn't hang. */
    private fun cancelPendingSmsRequest() {
        unregisterAllReceivers()
        pendingConsentIntent = null
        cancelOtpNotice()
        ignoreIllegalState {
            consumeSmsResult()?.invoke(
                Result.failure(
                    FlutterError(
                        "SMS_REQUEST_CANCELED",
                        "SMS request was canceled.",
                        SmartAuthRequestCanceled()
                    )
                )
            )
        }
    }

    private fun hintCanceledError() = FlutterError(
        "PHONE_NUMBER_HINT_CANCELED",
        "User canceled phone number hint request.",
        SmartAuthRequestCanceled()
    )

    /// Callbacks
    private fun onSmsConsentRequest(resultCode: Int, data: Intent?) {
        if (resultCode == RESULT_OK && data != null) {
            val message = data.getStringExtra(SmsRetriever.EXTRA_SMS_MESSAGE)
            if (message == null) {
                ignoreIllegalState {
                    consumeSmsResult()?.invoke(
                        Result.failure(
                            Exception("Failed to get SMS with user consent.")
                        )
                    )
                }
                return
            }
            ignoreIllegalState { consumeSmsResult()?.invoke(Result.success(message)) }
            return
        }

        if (resultCode == RESULT_CANCELED) {
            ignoreIllegalState {
                consumeSmsResult()?.invoke(
                    Result.failure(
                        FlutterError(
                            "USER_CONSENT_CANCELED",
                            "User canceled SMS consent request.",
                            SmartAuthRequestCanceled()
                        )
                    )
                )
            }
            return
        }

        ignoreIllegalState {
            consumeSmsResult()?.invoke(
                Result.failure(
                    Exception("Failed to get SMS with user consent.")
                )
            )
        }

    }

    private fun onPhoneNumberHintRequest(resultCode: Int, data: Intent?) {
        if (resultCode == RESULT_OK && data != null) {
            try {
                val phoneNumber = Identity.getSignInClient(mContext).getPhoneNumberFromIntent(data)
                ignoreIllegalState {
                    consumeHintResult()?.invoke(Result.success(phoneNumber))
                }
            } catch (e: Exception) {
                val message = "Failed to get phone number from intent: ${e.message}"
                Log.e(PLUGIN_TAG, message)
                ignoreIllegalState {
                    consumeHintResult()?.invoke(Result.failure(Exception(message)))
                }
            }
            return
        }

        if (resultCode == RESULT_CANCELED) {
            ignoreIllegalState {
                consumeHintResult()?.invoke(
                    Result.failure(
                        hintCanceledError()
                    )
                )
            }
            return
        }

        val message = "Failed to get phone number hint with resultCode: $resultCode"
        Log.e(PLUGIN_TAG, message)
        ignoreIllegalState {
            consumeHintResult()?.invoke(
                Result.failure(
                    FlutterError(
                        "PHONE_NUMBER_HINT_FAILED", message, null
                    )
                )
            )
        }
    }


    private fun detachActivity() {
        unwatchActivity()
        mActivity = null
        mBinding?.removeActivityResultListener(this)
        mBinding = null
    }

    private fun dispose() {
        unregisterAllReceivers()
        credentialManager.dispose()
        consumeSmsResult()
        consumeHintResult()
        detachActivity()
    }

    private fun unregisterAllReceivers() {
        unregisterSmsReceiver()
        unregisterConsentReceiver()
    }

    private fun unregisterSmsReceiver() {
        if (smsReceiver != null) {
            unregisterReceiver(smsReceiver)
            smsReceiver = null
        }
    }

    private fun unregisterConsentReceiver() {
        if (consentReceiver != null) {
            unregisterReceiver(consentReceiver)
            consentReceiver = null
        }
    }


    private fun unregisterReceiver(receiver: BroadcastReceiver?) {
        try {
            receiver?.let { mContext.unregisterReceiver(it) }
        } catch (exception: Exception) {
            Log.e(PLUGIN_TAG, "Unregistering receiver failed.", exception)
        }
    }

    private fun ignoreIllegalState(fn: () -> Unit) {
        try {
            fn()
        } catch (e: IllegalStateException) {
            Log.e(PLUGIN_TAG, "ignoring exception: $e")
        }
    }

    /**
     * SMS Retriever API
     * [https://developers.google.com/identity/sms-retriever/overview]
     */
    inner class SmsBroadcastReceiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (SmsRetriever.SMS_RETRIEVED_ACTION == intent.action) {
                unregisterSmsReceiver()
                if (intent.extras != null && intent.extras!!.containsKey(SmsRetriever.EXTRA_STATUS)) {
                    val extras = intent.extras!!
                    val smsRetrieverStatus = extras.get(SmsRetriever.EXTRA_STATUS) as Status
                    when (smsRetrieverStatus.statusCode) {
                        CommonStatusCodes.SUCCESS -> {
                            val smsContent = extras.getString(SmsRetriever.EXTRA_SMS_MESSAGE)
                            if (smsContent != null) {
                                ignoreIllegalState {
                                    consumeSmsResult()?.invoke(
                                        Result.success(smsContent)
                                    )
                                }
                            } else {
                                val message =
                                    "Retrieved SMS is null, check if SMS contains correct app signature"
                                Log.e(PLUGIN_TAG, message)
                                ignoreIllegalState {
                                    consumeSmsResult()?.invoke(Result.failure(Exception(message)))
                                }
                            }
                        }

                        CommonStatusCodes.TIMEOUT -> {
                            val message =
                                "SMS Retriever API timed out, check if SMS contains correct app signature"
                            Log.e(PLUGIN_TAG, message)
                            ignoreIllegalState {
                                consumeSmsResult()?.invoke(Result.failure(Exception(message)))
                            }
                        }

                        else -> {
                            val message =
                                "SMS Retriever API failed with status code: ${smsRetrieverStatus.statusCode}, check if SMS contains correct app signature"
                            Log.e(PLUGIN_TAG, message)
                            ignoreIllegalState {
                                consumeSmsResult()?.invoke(Result.failure(Exception(message)))
                            }
                        }
                    }
                } else {
                    val message =
                        "SMS Retriever API failed with no status code, check if SMS contains correct app signature"
                    Log.e(PLUGIN_TAG, message)
                    ignoreIllegalState {
                        consumeSmsResult()?.invoke(Result.failure(Exception(message)))
                    }
                }
            }
        }
    }

    /**
     * SMS User Consent API
     * [https://developers.google.com/identity/sms-retriever/user-consent/overview]
     */
    inner class ConsentBroadcastReceiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (SmsRetriever.SMS_RETRIEVED_ACTION == intent.action) {
                unregisterConsentReceiver()
                if (intent.extras != null && intent.extras!!.containsKey(SmsRetriever.EXTRA_STATUS)) {
                    val extras = intent.extras!!
                    val smsRetrieverStatus = extras.get(SmsRetriever.EXTRA_STATUS) as Status
                    when (smsRetrieverStatus.statusCode) {
                        CommonStatusCodes.SUCCESS -> {
                            try {
                                val consentIntent =
                                    extras.getParcelable<Intent>(SmsRetriever.EXTRA_CONSENT_INTENT)

                                if (consentIntent != null && mActivity != null && isForeground()) {
                                    this@SmartAuthPlugin.mActivity?.startActivityForResult(
                                        consentIntent, USER_CONSENT_REQUEST
                                    )
                                } else if (consentIntent != null) {
                                    // MITRA: MITRA is in the background (e.g. the student is
                                    // in Messages), where Android may block the pop-up. Keep
                                    // it, post a notice, and show it when MITRA is opened.
                                    pendingConsentIntent = consentIntent
                                    pendingConsentAt = SystemClock.elapsedRealtime()
                                    showOtpNotice()
                                } else {
                                    val message =
                                        "ConsentBroadcastReceiver error: Can't start consent intent. consentIntent or mActivity is null"
                                    Log.e(PLUGIN_TAG, message)
                                    ignoreIllegalState {
                                        consumeSmsResult()?.invoke(Result.failure(Exception(message)))
                                    }
                                }
                            } catch (e: ActivityNotFoundException) {
                                val message = "ConsentBroadcastReceiver error: $e"
                                Log.e(PLUGIN_TAG, message)
                                ignoreIllegalState {
                                    consumeSmsResult()?.invoke(Result.failure(Exception(message)))
                                }
                            }
                        }

                        CommonStatusCodes.TIMEOUT -> {
                            val message = "ConsentBroadcastReceiver Timeout"
                            Log.e(PLUGIN_TAG, message)
                            ignoreIllegalState {
                                consumeSmsResult()?.invoke(Result.failure(Exception(message)))
                            }
                        }

                        else -> {
                            val message =
                                "ConsentBroadcastReceiver failed with status code: ${smsRetrieverStatus.statusCode}"
                            Log.e(PLUGIN_TAG, message)
                            ignoreIllegalState {
                                consumeSmsResult()?.invoke(Result.failure(Exception(message)))
                            }
                        }

                    }
                } else {
                    val message = "ConsentBroadcastReceiver failed with no status code"
                    Log.e(PLUGIN_TAG, message)
                    ignoreIllegalState {
                        consumeSmsResult()?.invoke(Result.failure(Exception(message)))
                    }

                }

            }
        }
    }


    // ── MITRA: hold the SMS consent pop-up while MITRA is in the background ──

    private fun isForeground(): Boolean =
        activityResumed || mActivity?.hasWindowFocus() == true

    private fun watchActivity(activity: Activity) {
        unwatchActivity()
        val callbacks = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityResumed(a: Activity) {
                if (a === mActivity) {
                    activityResumed = true
                    launchPendingConsent()
                }
            }

            override fun onActivityPaused(a: Activity) {
                if (a === mActivity) activityResumed = false
            }

            override fun onActivityCreated(a: Activity, savedInstanceState: Bundle?) {}
            override fun onActivityStarted(a: Activity) {}
            override fun onActivityStopped(a: Activity) {}
            override fun onActivitySaveInstanceState(a: Activity, outState: Bundle) {}
            override fun onActivityDestroyed(a: Activity) {}
        }
        val app = activity.application
        app.registerActivityLifecycleCallbacks(callbacks)
        watchedApp = app
        lifecycleCallbacks = callbacks
    }

    private fun unwatchActivity() {
        val callbacks = lifecycleCallbacks
        if (callbacks != null) watchedApp?.unregisterActivityLifecycleCallbacks(callbacks)
        lifecycleCallbacks = null
        watchedApp = null
        activityResumed = false
    }

    /** MITRA is back on screen: show the held pop-up (Play services allows 5 min). */
    private fun launchPendingConsent() {
        val consentIntent = pendingConsentIntent ?: return
        pendingConsentIntent = null
        cancelOtpNotice()
        if (SystemClock.elapsedRealtime() - pendingConsentAt > CONSENT_MAX_AGE_MS) {
            ignoreIllegalState {
                consumeSmsResult()?.invoke(
                    Result.failure(Exception("SMS consent expired before MITRA was opened."))
                )
            }
            return
        }
        // Let the screen finish resuming before the pop-up opens.
        mainHandler.post {
            try {
                val activity = mActivity ?: throw IllegalStateException("No activity")
                activity.startActivityForResult(consentIntent, USER_CONSENT_REQUEST)
            } catch (e: Exception) {
                Log.e(PLUGIN_TAG, "Could not show the held SMS consent: $e")
                ignoreIllegalState { consumeSmsResult()?.invoke(Result.failure(e)) }
            }
        }
    }

    /** "Your OTP has arrived": tapping it opens MITRA, which shows the pop-up. */
    private fun showOtpNotice() {
        try {
            if (Build.VERSION.SDK_INT >= 33 &&
                ContextCompat.checkSelfPermission(
                    mContext, Manifest.permission.POST_NOTIFICATIONS
                ) != PackageManager.PERMISSION_GRANTED
            ) return
            if (Build.VERSION.SDK_INT >= 26) {
                val manager =
                    mContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                manager.createNotificationChannel(
                    NotificationChannel(
                        NOTICE_CHANNEL_ID, "OTP", NotificationManager.IMPORTANCE_HIGH
                    )
                )
            }
            val launch = mContext.packageManager
                .getLaunchIntentForPackage(mContext.packageName)
                ?.apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                } ?: return
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0)
            val tap = PendingIntent.getActivity(mContext, NOTICE_ID, launch, flags)
            val notice = NotificationCompat.Builder(mContext, NOTICE_CHANNEL_ID)
                .setSmallIcon(mContext.applicationInfo.icon)
                .setContentTitle(noticeTitle)
                .setContentText(noticeBody)
                .setStyle(NotificationCompat.BigTextStyle().bigText(noticeBody))
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_MESSAGE)
                .setAutoCancel(true)
                .setTimeoutAfter(CONSENT_MAX_AGE_MS)
                .setContentIntent(tap)
                .build()
            NotificationManagerCompat.from(mContext).notify(NOTICE_ID, notice)
        } catch (e: Exception) {
            Log.e(PLUGIN_TAG, "Could not post the OTP notice: $e")
        }
    }

    private fun cancelOtpNotice() {
        try {
            NotificationManagerCompat.from(mContext).cancel(NOTICE_ID)
        } catch (e: Exception) {
            Log.e(PLUGIN_TAG, "Could not cancel the OTP notice: $e")
        }
    }

    companion object {
        private const val PLUGIN_TAG = "Pinput/SmartAuth"
        private const val PHONE_NUMBER_HINT_REQUEST = 11100
        private const val USER_CONSENT_REQUEST = 11101

        // MITRA additions
        private const val NOTICE_METHOD_CHANNEL = "mitra/otp_notice"
        private const val NOTICE_CHANNEL_ID = "mitra_otp"
        private const val NOTICE_ID = 47011
        // Play services: the consent screen must open within 5 minutes.
        private const val CONSENT_MAX_AGE_MS = 270_000L
    }
}
