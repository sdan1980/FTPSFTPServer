import Foundation
import Darwin
import Network
import SystemConfiguration

public final class NetworkInterfaceMonitor {
    private var pathMonitor: NWPathMonitor?
    private let queue = DispatchQueue(label: "com.ftpsftpserver.netmonitor")
    private let lock = NSLock()
    private var onChange: (([NetworkInterfaceInfo]) -> Void)?

    public init() {}

    public func startMonitoring(onChange: @escaping ([NetworkInterfaceInfo]) -> Void) {
        stopMonitoring()
        lock.lock()
        self.onChange = onChange
        lock.unlock()
        onChange(Self.enumerateInterfaces())
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            guard let self = self else { return }
            self.lock.lock()
            let handler = self.onChange
            self.lock.unlock()
            guard let cb = handler else { return }
            let list = Self.enumerateInterfaces()
            cb(list)
        }
        monitor.start(queue: queue)
        self.pathMonitor = monitor
    }

    public func stopMonitoring() {
        lock.lock()
        onChange = nil
        lock.unlock()
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    public static func enumerateInterfaces() -> [NetworkInterfaceInfo] {
        let friendlyMap = buildFriendlyInterfaceNames()
        var results: [NetworkInterfaceInfo] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?

        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return results
        }
        defer { freeifaddrs(ifaddrPtr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback,
               let sa = interface.ifa_addr,
               sa.pointee.sa_family == UInt8(AF_INET) {
                let bsdName = String(cString: interface.ifa_name)
                // 跳过系统私有唤醒/点对点接口
                if !bsdName.hasPrefix("awdl") && !bsdName.hasPrefix("llw") && !bsdName.hasPrefix("anpi") {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let res = getnameinfo(
                        sa,
                        socklen_t(sa.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    if res == 0 {
                        let ip = String(cString: hostname)
                        // 过滤 169.254.x.x 链路本地无效地址（除非完全没有其他接口）
                        if !ip.hasPrefix("169.254.") {
                            let isVPN = bsdName.hasPrefix("utun") || bsdName.hasPrefix("ppp") || bsdName.hasPrefix("ipsec")
                            let display = friendlyMap[bsdName] ?? fallbackDisplayName(for: bsdName)
                            let info = NetworkInterfaceInfo(
                                bsdName: bsdName,
                                displayName: display,
                                ipAddress: ip,
                                isVPN: isVPN
                            )
                            if !results.contains(info) {
                                results.append(info)
                            }
                        }
                    }
                }
            }
            ptr = interface.ifa_next
        }

        // 排序：物理局域网网卡（en*）优先，其次桥接，最后 VPN
        results.sort { lhs, rhs in
            if lhs.isVPN != rhs.isVPN {
                return !lhs.isVPN
            }
            let lhsEn = lhs.bsdName.hasPrefix("en")
            let rhsEn = rhs.bsdName.hasPrefix("en")
            if lhsEn != rhsEn {
                return lhsEn
            }
            return lhs.bsdName < rhs.bsdName
        }

        return results
    }

    private static func buildFriendlyInterfaceNames() -> [String: String] {
        var map: [String: String] = [:]
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else {
            return map
        }
        for iface in interfaces {
            if let bsd = SCNetworkInterfaceGetBSDName(iface) as String?,
               let name = SCNetworkInterfaceGetLocalizedDisplayName(iface) as String? {
                map[bsd] = name
            }
        }
        return map
    }

    private static func fallbackDisplayName(for bsdName: String) -> String {
        if bsdName.hasPrefix("utun") || bsdName.hasPrefix("ipsec") || bsdName.hasPrefix("ppp") {
            return L10n.t("VPN 隧道", "VPN Tunnel")
        }
        if bsdName.hasPrefix("bridge") {
            return L10n.t("桥接网络", "Bridge Network")
        }
        if bsdName.hasPrefix("feth") || bsdName.hasPrefix("vmenet") {
            return L10n.t("虚拟网卡", "Virtual Interface")
        }
        if bsdName.hasPrefix("en") {
            return L10n.t("局域网网卡", "LAN Interface")
        }
        return bsdName
    }
}

/// Bonjour (mDNS) 局域网服务广播
public final class BonjourBroadcaster: NSObject, NetServiceDelegate {
    private var ftpService: NetService?
    private var sftpService: NetService?
    private let serviceName: String

    public init(serviceName: String = Host.current().localizedName ?? "Mac File Server") {
        self.serviceName = serviceName
        super.init()
    }

    public func publish(ftpPort: UInt16?, sftpPort: UInt16?) {
        stop()
        DispatchQueue.main.async {
            if let port = ftpPort {
                let svc = NetService(domain: "local.", type: "_ftp._tcp.", name: self.serviceName, port: Int32(port))
                svc.delegate = self
                svc.publish()
                self.ftpService = svc
            }
            if let port = sftpPort {
                let svc = NetService(domain: "local.", type: "_sftp-ssh._tcp.", name: self.serviceName, port: Int32(port))
                svc.delegate = self
                svc.publish()
                self.sftpService = svc
            }
        }
    }

    public func stop() {
        let work = {
            self.ftpService?.stop()
            self.ftpService = nil
            self.sftpService?.stop()
            self.sftpService = nil
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }
}
