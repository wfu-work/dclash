package com.cloudrift.dclash

import com.cloudrift.dclash.common.AccessControlMode
import com.cloudrift.dclash.models.SharedState
import com.cloudrift.dclash.service.models.AccessControlProps
import com.cloudrift.dclash.service.models.NotificationParams
import com.cloudrift.dclash.service.models.VpnOptions
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.runBlocking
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
            assertFalse(machine.requestStart().await())
            assertEquals(RunState.STOPPED, machine.runState.value)
            assertEquals(0L, machine.awaitRunTime())
            assertEquals("port_in_use", host.failure?.code)
            assertTrue(host.stops > 0)
            host.reply = """{"result":true}"""
            assertTrue(machine.requestStart().await())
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
        assertFalse(machine.requestStart().await())
        assertEquals(0, host.starts)
        assertEquals(0L, machine.awaitRunTime())
        assertNull(host.failure)
        host.permissionGranted = true
        assertTrue(machine.requestStart().await())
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
        assertFalse(pending.await())
        assertTrue(stop.await())
        assertNull(host.failure)
        assertEquals(RunState.STOPPED, machine.runState.value)
        assertEquals(0L, machine.awaitRunTime())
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
        var stops = 0
        var starts = 0
        var permissionGranted = true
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
        override fun app(): AppGateway? = null
        override fun notifyStopped(failure: ListenerFailure?) { this.failure = failure }
        override suspend fun quickSetup(initParams: String, setupParams: String) = Result.success("")
        override suspend fun startService(options: VpnOptions): Boolean {
            starts++
            entered.complete(Unit)
            gate?.await()
            requireListenerStarted(reply)
            runtime = ServiceRuntime(options.enable, 42L)
            return true
        }
        override suspend fun stopService() {
            stops++
            runtime = null
        }
    }
}
