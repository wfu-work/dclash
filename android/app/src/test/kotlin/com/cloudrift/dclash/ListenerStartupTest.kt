package com.cloudrift.dclash

import com.cloudrift.dclash.common.AccessControlMode
import com.cloudrift.dclash.models.SharedState
import com.cloudrift.dclash.service.models.AccessControlProps
import com.cloudrift.dclash.service.models.NotificationParams
import com.cloudrift.dclash.service.models.VpnOptions
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Test

class ListenerStartupTest {
    @Test
    fun onlyBooleanSuccessAllowsStartup() {
        requireListenerStarted("""{"result":true}""")
        for (response in listOf(null, "", "invalid", "{}", """{"result":"true"}""", """{"result":false}""")) {
            assertThrows(ListenerFailure::class.java) { requireListenerStarted(response) }
        }
    }

    @Test
    fun listenerConflictLeavesBothModesStoppedAndAllowsRetry() = runBlocking {
        for (vpn in listOf(false, true)) {
            val host = Host(this)
            val machine = ServiceStateMachine(host)
            machine.syncSharedState(state(vpn))
            val failure = machine.requestStart().await().reply(17)
            assertEquals(RunState.STOPPED, machine.runState.value)
            assertEquals(0L, machine.awaitRunTime())
            assertEquals(17, failure["revision"])
            assertEquals(false, failure["started"])
            assertEquals("port_in_use", failure["code"])
            assertEquals("mixed port busy", failure["message"])
            assertNull(host.failure)
            assertTrue(host.stops > 0)
            host.reply = """{"result":true}"""
            assertEquals(StartOutcome.Started, machine.requestStart().await())
            assertEquals(42L, machine.awaitRunTime())
            assertTrue(machine.requestStop().await())
        }
    }

    @Test
    fun permissionDenialDoesNotStartListenerOrPreventRetry() = runBlocking {
        val host = Host(this)
        host.permissionGranted = false
        host.reply = """{"result":true}"""
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(state(true))
        assertEquals("vpn_permission", machine.requestStart().await().reply(1)["code"])
        assertEquals(0, host.starts)
        assertEquals(0L, machine.awaitRunTime())
        assertNull(host.failure)
        host.permissionGranted = true
        assertEquals(StartOutcome.Started, machine.requestStart().await())
        assertTrue(machine.requestStop().await())
    }

    @Test
    fun stopSupersedesAnOutstandingListenerFailure() = runBlocking {
        val host = Host(this)
        val gate = CompletableDeferred<Unit>()
        host.gate = gate
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(state(false))
        val pending = machine.requestStart()
        host.entered.await()
        val stop = machine.requestStop()
        gate.complete(Unit)
        assertEquals(StartOutcome.Superseded, pending.await())
        assertTrue(stop.await())
        assertNull(host.failure)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(0L, machine.awaitRunTime())
    }

    @Test
    fun latePermissionCannotReviveCancelledStart() = runBlocking {
        val host = Host(this)
        val app = Prompt()
        host.gateway = app
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(state(true))
        val pending = machine.requestStart()
        assertTrue(machine.requestStop().await())
        assertTrue(pending.isCompleted)
        assertEquals("cancelled", pending.await().reply(5)["code"])
        app.notification(true)
        assertEquals(0, app.localRequests)
        val retry = machine.requestStart()
        app.notification(false)
        assertEquals("permission", retry.await().reply(7)["code"])
        assertEquals(0, host.starts)
        assertEquals(RunState.STOPPED, machine.runState.value)
    }

    @Test
    fun acknowledgementsReflectPublishedRuntime() = runBlocking {
        val host = Host(this)
        host.reply = """{"result":true}"""
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(state(false))
        host.publishRuntime = false
        assertEquals("android_start", machine.requestStart().await().reply(1)["code"])
        host.publishRuntime = true
        assertEquals(mapOf("started" to true, "revision" to 2), machine.requestStart().await().reply(2))
        assertEquals(StartOutcome.Started, machine.requestStart().await())
        assertEquals(2, host.starts)
        host.retainRuntime = true
        assertFalse(machine.requestStop().await())
        host.retainRuntime = false
        assertTrue(machine.requestStop().await())
    }

    @Test
    fun newerStartDoesNotWaitForStaleVpnPrompt() = runBlocking {
        val host = Host(this)
        host.reply = """{"result":true}"""
        val app = Prompt()
        host.gateway = app
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(state(true))
        val first = machine.requestStart()
        app.notification(true)
        val oldPrompt = withTimeout(2000) { app.firstVpnPrompt.await() }
        val newer = machine.requestStart()
        app.notification(true)
        assertEquals(StartOutcome.Superseded, first.await())
        assertEquals(StartOutcome.Started, withTimeout(2000) { newer.await() })
        oldPrompt(false)
        assertEquals(1, host.starts)
        assertEquals(42L, machine.awaitRunTime())
        assertTrue(machine.requestStop().await())
    }

    @Test
    fun externalStopsPreserveReasonAndIgnoreSupersededDisconnects() = runBlocking {
        val host = Host(this)
        host.reply = """{"result":true}"""
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(state(true))
        assertEquals(StartOutcome.Started, machine.requestStart().await())
        val old = machine.captureRequestToken()
        machine.handleStopAction()
        assertEquals(1, host.notifications)
        assertNull(host.failure)
        assertEquals(StartOutcome.Started, machine.requestStart().await())
        host.runtime = null
        machine.handleServiceLost(old)
        assertTrue(machine.isRunRequested)
        assertEquals(1, host.notifications)
        machine.handleServiceLost(machine.captureRequestToken())
        assertEquals("process_exit", host.failure?.code)
        assertFalse(machine.isRunRequested)
        assertEquals(StartOutcome.Started, machine.requestStart().await())
        machine.handleVpnRevokeAction()
        assertEquals("vpn_permission", host.failure?.code)
        assertEquals(0L, machine.awaitRunTime())
        assertEquals(3, host.notifications)
    }

    @Test
    fun repeatedStartsAndStopsHonorOnlyTheLastIntent() = runBlocking {
        val host = Host(this)
        host.reply = """{"result":true}"""
        val machine = ServiceStateMachine(host)
        machine.syncSharedState(state(false))
        val starts = List(50) { machine.requestStart().also { machine.requestStop() } }
        val last = machine.requestStart()
        starts.forEach { assertEquals(StartOutcome.Superseded, it.await()) }
        assertEquals(StartOutcome.Started, last.await())
        assertEquals(1, host.starts)
        assertTrue(machine.requestStop().await())
        assertEquals(0L, machine.awaitRunTime())
        assertEquals(0, host.notifications)
    }

    private class Prompt : AppGateway {
        lateinit var notification: (Boolean) -> Unit
        var localRequests = 0
        val firstVpnPrompt = CompletableDeferred<(Boolean) -> Unit>()
        override fun requestNotificationPermission(callback: (Boolean) -> Unit) {
            notification = callback
        }
        override fun requestLocalNetworkPermission(callback: (Boolean) -> Unit) {
            localRequests++
            callback(true)
        }
        override fun prepareVpn(enable: Boolean, callback: (Boolean) -> Unit) {
            if (!firstVpnPrompt.complete(callback)) callback(true)
        }
        override fun cancelVpnPreparation(callback: (Boolean) -> Unit) {}
    }

    private fun state(vpn: Boolean) = SharedState(
        vpnOptions = VpnOptions(
            vpn, 7890, false, true,
            AccessControlProps(false, AccessControlMode.REJECT_SELECTED, emptyList(), emptyList()),
            true, false, emptyList(), "mixed", emptyList(),
        ),
    )

    private class Host(override val scope: CoroutineScope) : ServiceStateHost {
        var reply = """{"error":{"code":"port_in_use","message":"mixed port busy"}}"""
        var failure: ListenerFailure? = null
        var notifications = 0
        var stops = 0
        var starts = 0
        var permissionGranted = true
        var gateway: AppGateway? = null
        var publishRuntime = true
        var retainRuntime = false
        val entered = CompletableDeferred<Unit>()
        var gate: CompletableDeferred<Unit>? = null
        override var runtime: ServiceRuntime? = null
        override val homeDirPath = ""
        override val sdkInt = 35
        override fun log(message: String) {}
        override fun showToast(message: String) {}
        override fun updateNotificationParams(params: NotificationParams) {}
        override fun loadSharedState() = SharedState()
        override fun isVpnPermissionGranted() = permissionGranted
        override fun isLocalNetworkPermissionGranted() = true
        override fun tile(): TileGateway? = null
        override fun app(): AppGateway? = gateway
        override fun notifyStopped(failure: ListenerFailure?) {
            notifications++
            this.failure = failure
        }
        override suspend fun quickSetup(initParams: String, setupParams: String) = Result.success("")
        override suspend fun startService(options: VpnOptions): Boolean {
            starts++
            entered.complete(Unit)
            gate?.await()
            requireListenerStarted(reply)
            if (publishRuntime) runtime = ServiceRuntime(options.enable, 42L)
            return true
        }
        override suspend fun stopService() {
            stops++
            if (!retainRuntime) runtime = null
        }
    }
}
