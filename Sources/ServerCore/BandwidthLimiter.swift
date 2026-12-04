import Foundation

/// 线程安全令牌桶带宽限速器（bytesPerSecond <= 0 表示不限速）
public final class BandwidthLimiter {
    private let lock = NSLock()
    private var bytesPerSecond: Double
    private var tokens: Double
    private var lastRefill: TimeInterval

    public init(bytesPerSecond: Double) {
        self.bytesPerSecond = max(0, bytesPerSecond)
        self.tokens = max(0, bytesPerSecond) * 0.25
        self.lastRefill = ProcessInfo.processInfo.systemUptime
    }

    public var isEnabled: Bool {
        lock.lock()
        let v = bytesPerSecond > 0
        lock.unlock()
        return v
    }

    public func updateLimit(bytesPerSecond: Double) {
        lock.lock()
        self.bytesPerSecond = max(0, bytesPerSecond)
        self.tokens = min(self.tokens, max(0, bytesPerSecond))
        self.lastRefill = ProcessInfo.processInfo.systemUptime
        lock.unlock()
    }

    /// 消耗指定字节数令牌；若超出当前速率上限，则平滑休眠等待对应时长。支持外部取消回调以快速响应踢人/停服。
    public func consume(bytes: Int, shouldCancel: (() -> Bool)? = nil) {
        guard bytes > 0 else { return }

        var remaining = Double(bytes)
        while remaining > 0 {
            if shouldCancel?() == true {
                return
            }
            var sleepDuration: TimeInterval = 0

            lock.lock()
            let rate = bytesPerSecond
            if rate <= 0 {
                lock.unlock()
                return
            }

            let now = ProcessInfo.processInfo.systemUptime
            let elapsed = max(0, now - lastRefill)
            lastRefill = now

            // 最多积攒 0.5 秒突发桶，避免长时间空闲后瞬间拉满
            let burstCap = max(rate * 0.5, 64 * 1024)
            tokens = min(burstCap, tokens + elapsed * rate)

            if tokens >= remaining {
                tokens -= remaining
                remaining = 0
            } else if tokens > 0 {
                remaining -= tokens
                tokens = 0
                sleepDuration = min(remaining / rate, 0.1)
            } else {
                sleepDuration = min(remaining / rate, 0.1)
            }
            lock.unlock()

            if sleepDuration > 0 {
                Thread.sleep(forTimeInterval: max(sleepDuration, 0.005))
            }
        }
    }
}
