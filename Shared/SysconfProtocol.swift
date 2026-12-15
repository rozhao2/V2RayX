import Foundation

public enum SysconfConstants {
    public static let version = "v2rayx_sysconf 2.0.0"
    public static let machServiceName = "cenmrev.V2RayX.sysconf"
    public static let daemonPlistName = "cenmrev.V2RayX.sysconf.plist"
    public static let defaultPACPort: UInt16 = 8070
    public static let helperBundleRelativePath = "Contents/Helpers/v2rayx_sysconf"
}

@objc(V2RayXSysconfXPCProtocol)
public protocol SysconfXPCProtocol {
    func getVersion(reply: @escaping @Sendable (String) -> Void)
    func applyOff(reply: @escaping @Sendable (Bool, String?) -> Void)
    func applyAuto(pacURL: String, reply: @escaping @Sendable (Bool, String?) -> Void)
    func applyGlobal(socksPort: Int, httpPort: Int, reply: @escaping @Sendable (Bool, String?) -> Void)
    func saveBackup(toPath path: String, reply: @escaping @Sendable (Bool, String?) -> Void)
    func restoreBackup(fromPath path: String, reply: @escaping @Sendable (Bool, String?) -> Void)
}
