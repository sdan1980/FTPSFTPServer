import Foundation
import IOKit.pwr_mgt

/// 服务运行时自动阻止系统休眠，避免大文件传输中途断网
public final class SleepPreventer {
    private var assertionID: IOPMAssertionID = 0
    private var isActive = false
    private let lock = NSLock()

    public init() {}

    deinit {
        stop()
    }

    public func start(reason: String = "FTP/SFTP 文件服务正在运行") {
        lock.lock()
        defer { lock.unlock() }
        guard !isActive else { return }

        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &id
        )
        if result == kIOReturnSuccess {
            assertionID = id
            isActive = true
        }
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard isActive else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        isActive = false
    }
}
