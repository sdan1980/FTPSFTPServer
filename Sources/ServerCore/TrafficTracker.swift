import Foundation

public final class TrafficTracker {
    private struct SessionEntry {
        var info: ActiveConnectionInfo
        let disconnectHandler: () -> Void
    }

    private let lock = NSLock()
    private var sessions: [UUID: SessionEntry] = [:]

    private var totalSentBytes: UInt64 = 0      // 服务端 -> 客户端（下载）
    private var totalReceivedBytes: UInt64 = 0  // 客户端 -> 服务端（上传）

    private var lastSampleTime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var lastSampleSent: UInt64 = 0
    private var lastSampleReceived: UInt64 = 0

    public init() {}

    @discardableResult
    public func registerConnection(
        protocolType: ServerProtocol,
        remoteAddress: String,
        disconnectHandler: @escaping () -> Void
    ) -> UUID {
        let info = ActiveConnectionInfo(
            protocolType: protocolType,
            remoteAddress: remoteAddress
        )
        lock.lock()
        sessions[info.id] = SessionEntry(info: info, disconnectHandler: disconnectHandler)
        lock.unlock()
        return info.id
    }

    public func unregisterConnection(_ id: UUID) {
        lock.lock()
        sessions.removeValue(forKey: id)
        lock.unlock()
    }

    public func updateUsername(id: UUID, username: String) {
        lock.lock()
        sessions[id]?.info.username = username
        lock.unlock()
    }

    public func updateCurrentFile(id: UUID, file: String?) {
        lock.lock()
        sessions[id]?.info.currentFile = file
        lock.unlock()
    }

    public func recordBytesSent(id: UUID, count: UInt64) {
        guard count > 0 else { return }
        lock.lock()
        totalSentBytes &+= count
        sessions[id]?.info.bytesSent &+= count
        lock.unlock()
    }

    public func recordBytesReceived(id: UUID, count: UInt64) {
        guard count > 0 else { return }
        lock.lock()
        totalReceivedBytes &+= count
        sessions[id]?.info.bytesReceived &+= count
        lock.unlock()
    }

    public func disconnect(id: UUID) {
        lock.lock()
        let handler = sessions[id]?.disconnectHandler
        lock.unlock()
        handler?()
    }

    public func disconnectAll() {
        lock.lock()
        let handlers = sessions.values.map { $0.disconnectHandler }
        lock.unlock()
        for handler in handlers {
            handler()
        }
    }

    public func resetCounters() {
        lock.lock()
        totalSentBytes = 0
        totalReceivedBytes = 0
        lastSampleSent = 0
        lastSampleReceived = 0
        lastSampleTime = ProcessInfo.processInfo.systemUptime
        lock.unlock()
    }

    public func activeCount() -> Int {
        lock.lock()
        let c = sessions.count
        lock.unlock()
        return c
    }

    public func sampleSnapshot() -> TrafficSnapshot {
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        let dt = max(now - lastSampleTime, 0.1)

        let deltaSent = totalSentBytes >= lastSampleSent ? (totalSentBytes - lastSampleSent) : 0
        let deltaRecv = totalReceivedBytes >= lastSampleReceived ? (totalReceivedBytes - lastSampleReceived) : 0

        let downSpeed = Double(deltaSent) / dt
        let upSpeed = Double(deltaRecv) / dt

        lastSampleTime = now
        lastSampleSent = totalSentBytes
        lastSampleReceived = totalReceivedBytes

        let list = sessions.values.map { $0.info }.sorted { $0.connectedAt < $1.connectedAt }
        let totalDown = totalSentBytes
        let totalUp = totalReceivedBytes
        lock.unlock()

        return TrafficSnapshot(
            activeConnections: list,
            downloadSpeedBps: downSpeed,
            uploadSpeedBps: upSpeed,
            totalDownloadedBytes: totalDown,
            totalUploadedBytes: totalUp
        )
    }
}
