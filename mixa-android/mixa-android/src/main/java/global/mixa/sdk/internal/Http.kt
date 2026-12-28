package global.mixa.sdk.internal

import android.net.TrafficStats
import java.net.HttpURLConnection
import java.net.URL

/** [status] is 0 when the request did not get a response. */
internal class HttpResult(val status: Int, val retryAfterMs: Long = 0)

internal fun interface Http {
    fun post(url: String, body: String): HttpResult
}

internal class UrlConnectionHttp(private val userAgent: String) : Http {
    override fun post(url: String, body: String): HttpResult {
        val bytes = body.toByteArray()
        // Without a tag, apps that check for untagged sockets in StrictMode are warned about the SDK.
        TrafficStats.setThreadStatsTag(TRAFFIC_TAG)
        val connection = URL(url).openConnection() as HttpURLConnection
        try {
            connection.requestMethod = "POST"
            connection.connectTimeout = 10_000
            connection.readTimeout = 15_000
            connection.useCaches = false
            // Events go only to the configured server. A redirect counts as a failure and is retried.
            connection.instanceFollowRedirects = false
            connection.doOutput = true
            connection.setFixedLengthStreamingMode(bytes.size)
            connection.setRequestProperty("Content-Type", "application/json")
            connection.setRequestProperty("User-Agent", userAgent)
            connection.outputStream.use { it.write(bytes) }

            val status = connection.responseCode
            // Reading the body to the end lets the connection be reused.
            (if (status < 400) connection.inputStream else connection.errorStream)?.use { it.readBytes() }
            val retryAfter = connection.getHeaderField("Retry-After")?.toLongOrNull() ?: 0
            return HttpResult(status, retryAfter.coerceIn(0, 300) * 1000)
        } catch (e: Exception) {
            connection.disconnect()
            throw e
        }
    }

    private companion object {
        const val TRAFFIC_TAG = 0x4D495841 // "MIXA"
    }
}
