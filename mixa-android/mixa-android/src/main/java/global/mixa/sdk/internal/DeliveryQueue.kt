package global.mixa.sdk.internal

import java.io.File
import java.util.concurrent.Executor
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import kotlin.random.Random

internal enum class Delivery { DELIVERED, QUEUED, REJECTED }

/**
 * Sends items in order and keeps them on disk until the server accepts them.
 *
 * Each item is its own file, so adding one costs a single small write however long the queue is, and a
 * crash cannot damage the others. All methods must run on [worker]; only [post] runs on [network].
 */
internal class DeliveryQueue(
    private val dir: File,
    private val maxItems: Int,
    private val maxBatch: Int,
    private val worker: ScheduledExecutorService,
    private val network: Executor,
    private val clock: () -> Long,
    private val log: (String) -> Unit,
    private val post: (List<String>) -> HttpResult,
) {
    private class Item(val file: File, val createdAt: Long, val body: String, var onResult: ((Delivery) -> Unit)?) {
        val size = body.toByteArray().size

        fun report(result: Delivery) {
            onResult?.invoke(result)
            onResult = null
        }
    }

    private var items = mutableListOf<Item>()
    private var sequence = 0
    private var sending = false
    private var foreground = false
    private var failures = 0
    private var timer: ScheduledFuture<*>? = null

    /** Number of items still to be sent one at a time, to find the one the server rejected. */
    private var isolate = 0

    fun load() {
        dir.mkdirs()
        for (file in dir.listFiles().orEmpty().sortedBy { it.name }) {
            val createdAt = file.name.substringBefore('_').toLongOrNull()
            val body = if (createdAt != null && file.extension == "json") readOrNull(file) else null
            if (createdAt == null || body.isNullOrEmpty()) file.delete()
            else items += Item(file, createdAt, body, null)
        }
    }

    fun add(body: String, immediate: Boolean = false, onResult: ((Delivery) -> Unit)? = null) {
        val now = clock()
        val name = "%013d_%06d".format(java.util.Locale.ROOT, now, sequence++)
        val item = Item(File(dir, "$name.json"), now, body, onResult)
        try {
            writeAtomically(item.file, body)
        } catch (e: Exception) {
            log("Could not store an item, keeping it in memory: $e")
        }
        items += item
        while (items.size > maxItems) drop(items.first(), "queue is full")
        if (immediate) send() else schedule()
    }

    fun setForeground(value: Boolean) {
        foreground = value
        failures = 0
        send()
    }

    /** Sends until the queue is empty or a request fails. */
    fun send() {
        timer?.cancel(false)
        timer = null
        if (sending) return

        val oldest = clock() - MAX_AGE_MS
        items.filter { it.createdAt < oldest }.forEach { drop(it, "older than 7 days") }
        val batch = nextBatch()
        if (batch.isEmpty()) return

        sending = true
        network.execute {
            val result = try {
                post(batch.map { it.body })
            } catch (e: Throwable) {
                // Even an Error must not leave this thread: Android would end the host app.
                log("Request failed: $e")
                HttpResult(0)
            }
            worker.execute {
                sending = false
                handle(batch, result)
            }
        }
    }

    fun clear() {
        items.toList().forEach { drop(it, "consent withdrawn") }
        dir.listFiles()?.forEach { it.delete() }
        isolate = 0
    }

    private fun nextBatch(): List<Item> {
        val limit = if (isolate > 0) 1 else maxBatch
        var bytes = 0
        return items.take(limit).takeWhile { item ->
            bytes += item.size + 1
            bytes <= MAX_BATCH_BYTES || item === items.first()
        }
    }

    private fun handle(batch: List<Item>, result: HttpResult) {
        when (result.status) {
            in 200..299 -> {
                log("Sent ${batch.size} item(s)")
                failures = 0
                isolate = (isolate - batch.size).coerceAtLeast(0)
                batch.forEach { finish(it, Delivery.DELIVERED) }
                send()
            }

            400, 413, 422 -> {
                failures = 0
                if (batch.size == 1) {
                    isolate = (isolate - 1).coerceAtLeast(0)
                    drop(batch.first(), "rejected with HTTP ${result.status}")
                } else {
                    isolate = batch.size
                }
                send()
            }

            else -> {
                failures++
                items.forEach { it.report(Delivery.QUEUED) }
                // One failing order must not hold back the ones behind it.
                if (maxBatch == 1 && result.status > 0 && items.remove(batch.first())) items += batch.first()
                log("HTTP ${result.status}, will retry")
                schedule(result.retryAfterMs, if (result.status > 0) MAX_SERVER_BACKOFF_MS else MAX_OFFLINE_BACKOFF_MS)
            }
        }
    }

    /** No timers run in the background; the next foreground sends whatever is left. */
    private fun schedule(retryAfterMs: Long = 0, maxBackoffMs: Long = MAX_OFFLINE_BACKOFF_MS) {
        if (!foreground || sending || timer != null || items.isEmpty()) return
        val longest = (FLUSH_DELAY_MS shl failures.coerceAtMost(8)).coerceAtMost(maxBackoffMs)
        // Spread out, so that phones do not all return at once to a server that is recovering.
        val backoff = if (failures == 0) longest else Random.nextLong(longest / 2, longest + 1)
        timer = worker.schedule({ timer = null; send() }, maxOf(backoff, retryAfterMs), TimeUnit.MILLISECONDS)
    }

    private fun drop(item: Item, reason: String) {
        log("Dropped an item: $reason")
        finish(item, Delivery.REJECTED)
    }

    private fun finish(item: Item, result: Delivery) {
        items.remove(item)
        item.file.delete()
        item.report(result)
    }

    companion object {
        const val FLUSH_DELAY_MS = 2_000L
        private const val MAX_OFFLINE_BACKOFF_MS = 60_000L
        private const val MAX_SERVER_BACKOFF_MS = 5 * 60_000L
        private const val MAX_AGE_MS = 7 * 24 * 60 * 60 * 1000L

        /** The server accepts bodies up to 64 KB. */
        private const val MAX_BATCH_BYTES = 60 * 1024

        fun readOrNull(file: File): String? = try {
            file.readText()
        } catch (_: Exception) {
            null
        }

        fun writeAtomically(file: File, text: String) {
            file.parentFile?.mkdirs()
            val temp = File(file.path + ".tmp")
            temp.writeText(text)
            if (!temp.renameTo(file)) throw java.io.IOException("Could not rename $temp")
        }
    }
}
