import Foundation

@main
struct ConnectionDiagnosticsTests {
    static func main() throws {
        let host = "192.168.3.9"
        func message(_ code: URLError.Code) -> String {
            CertificateProbeFailure(URLError(code), host: host, port: 39875).localizedDescription
        }
        func expect(_ condition: @autoclosure () -> Bool, _ label: String) throws {
            guard condition() else { throw NSError(domain: "ConnectionDiagnosticsTests", code: 1,
                                                   userInfo: [NSLocalizedDescriptionKey: label]) }
            print("PASS: " + label)
        }
        let timeout = message(.timedOut)
        try expect(timeout.contains("192.168.3.9:39875") && timeout.contains("超时") && timeout.contains("防火墙") && timeout.contains("-1001"),
                   "timeout keeps the target, error code and firewall recovery action")
        let refused = message(.cannotConnectToHost)
        try expect(refused.contains("39875") && refused.contains("Windows 程序") && refused.contains("-1004") && refused != timeout,
                   "connection refusal differs from timeout")
        let unavailable = message(.notConnectedToInternet)
        try expect(unavailable.contains("本地网络") && unavailable.contains("Wi-Fi") && unavailable.contains("-1009") && !unavailable.contains("证书"),
                   "local network failure gives permission and Wi-Fi guidance, not a certificate error")
        let tls = message(.secureConnectionFailed)
        try expect(tls.contains("加密握手") && tls.contains("-1200") && !tls.contains("超时"),
                   "TLS failures retain their distinct error code")
        let changed = friendlyError(GlassError.certificateChanged)
        try expect(changed.contains("指纹") && changed.contains("中止"), "pinned certificate mismatch still stops the connection")
        let domainError = NSError(domain: "CustomConnectionDomain", code: 77,
                                  userInfo: [NSLocalizedDescriptionKey:"custom diagnostic"])
        let detail = CertificateProbeFailure(domainError, host: host, port: 39875).localizedDescription
        try expect(detail.contains("custom diagnostic") && detail.contains("CustomConnectionDomain") && detail.contains("77"),
                   "non-URL errors retain their original diagnostic")
        print("PASS: all connection diagnostic regressions")
    }
}
