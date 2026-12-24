package com.cloudrift.dclash

import com.cloudrift.dclash.common.RunIntentArbiter
import com.cloudrift.dclash.models.SharedState
import com.cloudrift.dclash.service.models.NotificationParams
import com.cloudrift.dclash.service.models.VpnOptions
import com.google.gson.Gson
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.async
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

enum class RunState {
    STARTED,
    STARTING,
    STOPPING,
    STOPPED,
}

internal typealias RunRequest = RunIntentArbiter.Token

internal const val MISSING_CONFIG_MESSAGE = "No configuration found."
internal const val INVALID_CONFIG_MESSAGE = "Invalid configuration."
internal const val VPN_PERMISSION_MESSAGE = "VPN permission required."
internal const val START_FAILED_MESSAGE = "Failed to start service."

internal sealed interface StartOutcome {
    data object Started : StartOutcome
    data object Superseded : StartOutcome
    data class Failed(val error: ListenerFailure) : StartOutcome

    fun reply(revision: Int): Map<String, Any?> = when (this) {
        Started -> mapOf("revision" to revision, "started" to true)
        Superseded -> mapOf(
            "revision" to revision, "started" to false,
            "code" to "cancelled", "message" to "Core start was superseded",
        )
        is Failed -> mapOf(
            "revision" to revision, "started" to false,
            "code" to error.code, "message" to error.message,
        )
    }
}

/**
 * Callers request a transition; the newest request always wins. No step assigns [runState]:
 * [publish] derives it from the latest intent, the transition in flight and what the host really
 * runs, so no path can leave it claiming a service that is not there.
 */
internal class ServiceStateMachine(private val host: ServiceStateHost) {
    private val transitionLock = Mutex()
    private val startPreparationLock = Mutex()
    private val mutableRunState = MutableStateFlow(RunState.STOPPED)
    private val arbiter = RunIntentArbiter()
    private var pendingStart: CompletableDeferred<StartOutcome>? = null

    @Volatile
    private var sharedState = SharedState()

    private var pendingVpnPreparation: CompletableDeferred<Boolean>? = null

    @Volatile
    private var transition: RunState? = null

    val runState = mutableRunState.asStateFlow()

    val isRunRequested: Boolean
        get() = arbiter.isRunningRequested

    suspend fun handleToggleAction() {
        if (isRunRequested) {
            handleStopAction()
        } else {
            handleStartAction()
        }
    }

    suspend fun awaitRunTime(): Long = transitionLock.withLock {
        host.runtime?.startedAtMillis?.takeIf { isRunRequested } ?: 0L
    }

    fun captureRequestToken(): RunRequest = arbiter.current()

    /**
     * Settles the state after the bound service was lost. [token] is the request that was current
     * when the loss was observed, so a start that raced ahead of this callback keeps its intent.
     */
    suspend fun handleServiceLost(token: RunRequest) {
        val dropped = transitionLock.withLock {
            if (host.runtime != null) {
                return@withLock false
            }
            synchronized(this) {
                val reset = arbiter.resetToStopped(token)
                if (reset) {
                    pendingStart?.complete(
                        StartOutcome.Failed(ListenerFailure("android_start", START_FAILED_MESSAGE)),
                    )
                    pendingVpnPreparation?.complete(false)
                }
                publish()
                reset
            }
        }
        if (dropped) {
            host.notifyStopped(ListenerFailure("process_exit", "Android service disconnected"))
        }
    }

    suspend fun handleStartAction() {
        if (isRunRequested) {
            return
        }
        val tile = host.tile()
        if (tile != null) {
            tile.handleStart()
            return
        }
        startFromPreferences()
    }

    suspend fun handleStopAction(failure: ListenerFailure? = null) {
        if (!isRunRequested) {
            return
        }
        host.showToast(sharedState.stopTip)
        if (requestStop().await()) host.notifyStopped(failure)
    }

    suspend fun handleVpnRevokeAction() {
        if (host.runtime?.vpn != true) {
            return
        }
        handleStopAction(ListenerFailure("vpn_permission", "VPN permission was revoked"))
    }

    fun requestStart(): Deferred<StartOutcome> {
        if (isStartedAs(sharedState.vpnOptions)) {
            return CompletableDeferred(StartOutcome.Started)
        }
        return launchStart(createRequest(running = true))
    }

    fun requestStop(): Deferred<Boolean> {
        val request = createRequest(running = false)
        return host.scope.async { stop(request) }
    }

    fun syncSharedState(state: SharedState) {
        sharedState = state
        applySharedState()
    }

    // No new request for a settled run: one refused at a prompt would take the service down.
    private fun isStartedAs(options: VpnOptions?): Boolean =
        runState.value == RunState.STARTED && host.runtime?.vpn == options?.enable

    // The intent is claimed before the Core is set up, so a second action that lands meanwhile
    // toggles this start off instead of racing a second setup against it.
    private suspend fun startFromPreferences() {
        val request = createRequest(running = true)
        sharedState = host.loadSharedState()
        val outcome = when {
            sharedState.setupParams == null || sharedState.vpnOptions == null -> {
                host.showToast(MISSING_CONFIG_MESSAGE)
                abandon(request, ListenerFailure("config", MISSING_CONFIG_MESSAGE))
            }
            !setupCore() -> abandon(request, ListenerFailure("config", INVALID_CONFIG_MESSAGE))
            else -> launchStart(request).await().also {
                if (it is StartOutcome.Failed) host.showToast(START_FAILED_MESSAGE)
            }
        }
        // A tile/always-on start has no waiting method-channel caller.
        if (outcome is StartOutcome.Failed) host.notifyStopped(outcome.error)
    }

    private fun launchStart(request: RunRequest): Deferred<StartOutcome> {
        val result = CompletableDeferred<StartOutcome>()
        synchronized(this) {
            if (!isCurrent(request)) return CompletableDeferred(StartOutcome.Superseded)
            pendingStart = result
        }
        result.invokeOnCompletion {
            synchronized(this) { if (pendingStart === result) pendingStart = null }
        }
        fun launch(permitted: Boolean) {
            if (!isCurrent(request)) {
                result.complete(StartOutcome.Superseded)
                return
            }
            host.scope.launch {
                try {
                    val outcome = if (permitted) {
                        start(request)
                    } else {
                        abandon(request, ListenerFailure("permission", "Notification permission denied"))
                    }
                    result.complete(outcome)
                } catch (error: CancellationException) {
                    result.cancel(error)
                    throw error
                } catch (error: Exception) {
                    result.completeExceptionally(error)
                }
            }
        }
        val app = host.app()
        if (app != null) {
            app.requestNotificationPermission { permitted ->
                if (permitted && isCurrent(request)) {
                    app.requestLocalNetworkPermission { launch(true) }
                } else {
                    launch(false)
                }
            }
        } else {
            launch(true)
        }
        return result
    }

    private fun applySharedState() {
        host.updateNotificationParams(notificationParams(sharedState))
    }

    private suspend fun setupCore(): Boolean {
        applySharedState()
        host.showToast(sharedState.startTip)
        return host.quickSetup(
            initParams(host.homeDirPath, host.sdkInt),
            Gson().toJson(sharedState.setupParams),
        ).fold(
            onSuccess = { message ->
                if (message.isEmpty()) {
                    true
                } else {
                    host.log("Unable to set up core: $message")
                    showConfigError(message)
                    false
                }
            },
            onFailure = { error ->
                host.log("Unable to set up core: $error")
                showConfigError(error.message)
                false
            },
        )
    }

    private fun showConfigError(message: String?) {
        host.showToast(message?.takeIf { it.isNotBlank() } ?: INVALID_CONFIG_MESSAGE)
    }

    private suspend fun start(request: RunRequest): StartOutcome {
        val started = try {
            startPreparationLock.withLock { runStart(request) }
        } catch (error: ListenerFailure) {
            return abandon(request, error)
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            host.log("Unable to process service start request: $error")
            false
        }
        return if (started) StartOutcome.Started else abandon(request)
    }

    private suspend fun abandon(
        request: RunRequest,
        failure: ListenerFailure = ListenerFailure("android_start", START_FAILED_MESSAGE),
    ): StartOutcome {
        val dropped = arbiter.resetToStopped(request)
        reconcileStopped()
        return if (dropped) StartOutcome.Failed(failure) else StartOutcome.Superseded
    }

    private suspend fun runStart(request: RunRequest): Boolean {
        if (!isCurrent(request)) {
            return false
        }
        val options = sharedState.vpnOptions ?: throw ListenerFailure("config", MISSING_CONFIG_MESSAGE)
        if (!prepareVpn(request, options)) {
            if (host.app() == null && isCurrent(request)) {
                host.showToast(VPN_PERMISSION_MESSAGE)
            }
            throw ListenerFailure("vpn_permission", VPN_PERMISSION_MESSAGE)
        }
        return transitionLock.withLock {
            when {
                !isCurrent(request) -> false
                host.runtime?.vpn == options.enable -> true
                else -> transitioning(RunState.STARTING) {
                    host.startService(withLocalNetworkFallback(options)) &&
                        host.runtime?.vpn == options.enable && isCurrent(request)
                }
            }
        }
    }

    // system/mixed hand TCP to the kernel via the tun subnet, which Android 17 gates as local network.
    private fun withLocalNetworkFallback(options: VpnOptions): VpnOptions {
        if (!options.enable || options.stack !in KERNEL_TCP_STACKS ||
            host.isLocalNetworkPermissionGranted()
        ) {
            return options
        }
        host.showToast(sharedState.localNetworkTip)
        return options.copy(stack = FALLBACK_STACK)
    }

    // A failed start can own resources even before a runtime is published.
    private suspend fun reconcileStopped() = transitionLock.withLock {
        when {
            isRunRequested -> publish()
            host.runtime != null -> stopLocked()
            else -> {
                stopService()
                publish()
            }
        }
    }

    private suspend fun stop(request: RunRequest): Boolean = transitionLock.withLock {
        if (!isCurrent(request)) {
            return@withLock false
        }
        if (host.runtime != null) {
            stopLocked()
        }
        isCurrent(request) && host.runtime == null
    }

    private suspend fun stopLocked() = transitioning(RunState.STOPPING) { stopService() }

    private suspend fun stopService() {
        try {
            host.stopService()
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            host.log("Unable to stop service: $error")
        }
    }

    private inline fun <T> transitioning(state: RunState, block: () -> T): T {
        transition = state
        publish()
        try {
            return block()
        } finally {
            transition = null
            publish()
        }
    }

    @Synchronized
    private fun publish() {
        mutableRunState.value = transition ?: when {
            host.runtime == null -> RunState.STOPPED
            isRunRequested -> RunState.STARTED
            else -> RunState.STOPPING
        }
    }

    private suspend fun prepareVpn(request: RunRequest, options: VpnOptions): Boolean {
        val app = host.app()
            ?: return !options.enable || host.isVpnPermissionGranted()
        val result = CompletableDeferred<Boolean>()
        val callback: (Boolean) -> Unit = { result.complete(it) }
        // Register under the same lock that replaces the intent. A newer
        // start must be able to release the preparation lock without waiting
        // for the previous system dialog to return.
        synchronized(this) {
            if (!isCurrent(request)) return false
            pendingVpnPreparation = result
        }
        try {
            if (!result.isCompleted) app.prepareVpn(options.enable, callback)
            return result.await()
        } finally {
            synchronized(this) {
                if (pendingVpnPreparation === result) pendingVpnPreparation = null
            }
            app.cancelVpnPreparation(callback)
        }
    }

    @Synchronized
    private fun createRequest(running: Boolean): RunRequest {
        val request = arbiter.request(running)
        pendingStart?.complete(StartOutcome.Superseded)
        pendingVpnPreparation?.complete(false)
        publish()
        return request
    }

    private fun isCurrent(request: RunRequest): Boolean = arbiter.isCurrent(request)

    internal companion object {
        val KERNEL_TCP_STACKS = setOf("system", "mixed")
        const val FALLBACK_STACK = "gvisor"

        /**
         * The Core init payload. The key spelling is a cross-language contract with the Go wrapper,
         * not an implementation detail.
         */
        fun initParams(homeDirPath: String, sdkInt: Int): String = Gson().toJson(
            mapOf(
                "home-dir" to homeDirPath,
                "version" to sdkInt,
            ),
        )

        fun notificationParams(state: SharedState): NotificationParams = NotificationParams(
            title = state.currentProfileName,
            stopText = state.stopText,
            onlyStatisticsProxy = state.onlyStatisticsProxy,
            showStopAction = state.showStopAction,
        )
    }
}
