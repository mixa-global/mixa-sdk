import Foundation

enum Delivery: Sendable {
    case delivered, queued, rejected
}

/// Sends items in order and keeps them on disk until the server accepts them.
///
/// Each item is its own file, so adding one costs a single small write however long the queue is, and a
/// crash cannot damage the others. All methods must run on `worker`, which protects every property.
final class DeliveryQueue: @unchecked Sendable {
    typealias Post = @Sendable ([Data], @escaping @Sendable (HTTPResult) -> Void) -> Void

    private final class Item: @unchecked Sendable {
        let file: URL
        let createdAt: Int64
        let body: Data
        private var onResult: (@Sendable (Delivery) -> Void)?

        init(file: URL, createdAt: Int64, body: Data, onResult: (@Sendable (Delivery) -> Void)?) {
            self.file = file
            self.createdAt = createdAt
            self.body = body
            self.onResult = onResult
        }

        func report(_ result: Delivery) {
            onResult?(result)
            onResult = nil
        }
    }

    static let flushDelay: TimeInterval = 2
    private static let maxOfflineBackoff: TimeInterval = 60
    private static let maxServerBackoff: TimeInterval = 5 * 60
    private static let maxAge: Int64 = 7 * 24 * 60 * 60 * 1000
    /// The server accepts bodies up to 64 KB.
    private static let maxBatchBytes = 60 * 1024

    private let directory: URL
    private let maxItems: Int
    private let maxBatch: Int
    private let worker: DispatchQueue
    private let clock: @Sendable () -> Int64
    private let log: @Sendable (String) -> Void
    private let post: Post

    private var items: [Item] = []
    private var sequence = 0
    private var sending = false
    private var foreground = false
    private var failures = 0
    private var timer: DispatchWorkItem?
    private var idleHandlers: [@Sendable () -> Void] = []

    /// Number of items still to be sent one at a time, to find the one the server rejected.
    private var isolate = 0

    init(
        directory: URL,
        maxItems: Int,
        maxBatch: Int,
        worker: DispatchQueue,
        clock: @escaping @Sendable () -> Int64,
        log: @escaping @Sendable (String) -> Void,
        post: @escaping Post
    ) {
        self.directory = directory
        self.maxItems = maxItems
        self.maxBatch = maxBatch
        self.worker = worker
        self.clock = clock
        self.log = log
        self.post = post
    }

    func load() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in files().sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let timestamp = file.lastPathComponent.split(separator: "_").first.flatMap { Int64($0) }
            if let timestamp, let body = try? Data(contentsOf: file), !body.isEmpty {
                items.append(Item(file: file, createdAt: timestamp, body: body, onResult: nil))
            } else {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func add(_ body: Data, immediate: Bool = false, onResult: (@Sendable (Delivery) -> Void)? = nil) {
        let now = clock()
        let name = String(format: "%013lld_%06d.json", now, sequence)
        sequence += 1
        let item = Item(file: directory.appendingPathComponent(name), createdAt: now, body: body, onResult: onResult)
        do {
            try body.write(to: item.file, options: .atomic)
        } catch {
            log("Could not store an item, keeping it in memory: \(error)")
        }
        items.append(item)
        while items.count > maxItems { drop(items[0], "queue is full") }
        if immediate { send() } else { schedule() }
    }

    func setForeground(_ value: Bool) {
        foreground = value
        failures = 0
        send()
    }

    /// Sends until the queue is empty or a request fails, then calls `completion`.
    func send(completion: (@Sendable () -> Void)? = nil) {
        if let completion { idleHandlers.append(completion) }
        timer?.cancel()
        timer = nil
        guard !sending else { return }

        let oldest = clock() - Self.maxAge
        items.filter { $0.createdAt < oldest }.forEach { drop($0, "older than 7 days") }
        let batch = nextBatch()
        guard !batch.isEmpty else { return becameIdle() }

        sending = true
        post(batch.map(\.body)) { [self] result in
            worker.async { [self] in
                sending = false
                handle(batch, result)
            }
        }
    }

    func clear() {
        items.forEach { drop($0, "consent withdrawn") }
        files().forEach { try? FileManager.default.removeItem(at: $0) }
        isolate = 0
    }

    private func files() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    private func nextBatch() -> [Item] {
        var bytes = 0
        var batch: [Item] = []
        for item in items.prefix(isolate > 0 ? 1 : maxBatch) {
            bytes += item.body.count + 1
            if bytes > Self.maxBatchBytes, !batch.isEmpty { break }
            batch.append(item)
        }
        return batch
    }

    private func handle(_ batch: [Item], _ result: HTTPResult) {
        switch result.status {
        case 200..<300:
            log("Sent \(batch.count) item(s)")
            failures = 0
            isolate = max(0, isolate - batch.count)
            batch.forEach { finish($0, .delivered) }
            send()

        case 400, 413, 422:
            failures = 0
            if batch.count == 1 {
                isolate = max(0, isolate - 1)
                drop(batch[0], "rejected with HTTP \(result.status)")
            } else {
                isolate = batch.count
            }
            send()

        default:
            failures += 1
            items.forEach { $0.report(.queued) }
            // One failing order must not hold back the ones behind it.
            if maxBatch == 1, result.status > 0, let index = items.firstIndex(where: { $0 === batch[0] }) {
                items.append(items.remove(at: index))
            }
            log("HTTP \(result.status), will retry")
            schedule(
                retryAfter: result.retryAfter,
                maxBackoff: result.status > 0 ? Self.maxServerBackoff : Self.maxOfflineBackoff
            )
            becameIdle()
        }
    }

    private func becameIdle() {
        let handlers = idleHandlers
        idleHandlers = []
        handlers.forEach { $0() }
    }

    /// No timers run in the background; the next foreground sends whatever is left.
    private func schedule(retryAfter: TimeInterval = 0, maxBackoff: TimeInterval = maxOfflineBackoff) {
        guard foreground, !sending, timer == nil, !items.isEmpty else { return }
        let longest = min(Self.flushDelay * pow(2, Double(min(failures, 8))), maxBackoff)
        // Spread out, so that phones do not all return at once to a server that is recovering.
        let backoff = failures == 0 ? longest : Double.random(in: longest / 2...longest)
        let work = DispatchWorkItem { [weak self] in
            self?.timer = nil
            self?.send()
        }
        timer = work
        worker.asyncAfter(deadline: .now() + max(backoff, retryAfter), execute: work)
    }

    private func drop(_ item: Item, _ reason: String) {
        log("Dropped an item: \(reason)")
        finish(item, .rejected)
    }

    private func finish(_ item: Item, _ result: Delivery) {
        items.removeAll { $0 === item }
        try? FileManager.default.removeItem(at: item.file)
        item.report(result)
    }
}
