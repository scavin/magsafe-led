import Foundation
import LEDProtocol

/// Per-UID token bucket rate limiter preventing excessive SMC writes or request flooding.
public final class TokenBucketRateLimiter: @unchecked Sendable {
    private struct Bucket {
        var tokens: Double
        var lastRefill: Date
    }

    private let lock = NSLock()
    private let capacity: Double
    private let refillPerSecond: Double
    private let nowProvider: @Sendable () -> Date
    private var buckets: [UInt32: Bucket] = [:]

    public init(
        capacity: Double = ProtocolLimits.rateLimitBurst,
        refillPerSecond: Double = ProtocolLimits.rateLimitRefillPerSecond,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.capacity = capacity
        self.refillPerSecond = refillPerSecond
        self.nowProvider = nowProvider
    }

    public func allow(uid: UInt32) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let now = nowProvider()
        var bucket = buckets[uid] ?? Bucket(tokens: capacity, lastRefill: now)

        let elapsed = max(0, now.timeIntervalSince(bucket.lastRefill))
        bucket.tokens = min(capacity, bucket.tokens + elapsed * refillPerSecond)
        bucket.lastRefill = now

        if bucket.tokens >= 1.0 {
            bucket.tokens -= 1.0
            buckets[uid] = bucket
            return true
        }

        buckets[uid] = bucket
        return false
    }
}
