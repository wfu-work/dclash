package com.cloudrift.dclash

import com.google.gson.JsonParser

internal class ListenerFailure(val code: String, message: String) : Exception(message)

/** Only an explicit success from the Go listener admits a running session. */
internal fun requireListenerStarted(response: String?) {
    val fallback = "Android core did not confirm listener startup"
    try {
        val envelope = JsonParser.parseString(response).asJsonObject
        val error = envelope.getAsJsonObject("error")
        if (error != null) {
            throw ListenerFailure(
                error.get("code")?.asString ?: "listener_failed",
                error.get("message")?.asString ?: fallback,
            )
        }
        val result = envelope.getAsJsonPrimitive("result")
        if (result != null && result.isBoolean && result.asBoolean) return
    } catch (error: ListenerFailure) {
        throw error
    } catch (_: RuntimeException) {
        // A missing or malformed reply must follow the same cleanup path.
    }
    throw ListenerFailure("listener_failed", fallback)
}
