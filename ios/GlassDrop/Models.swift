import Foundation

struct PairedComputer: Codable, Identifiable, Sendable {
    var id: String
    var name: String
    var host: String
    var port: Int
    var certificateSHA256: String
    var token: String
}

struct ServerInfo: Decodable, Sendable {
    let `protocol`: Int
    let version: String
    let deviceId: String
    let name: String
    let port: Int
    let platform: String
}

struct PairResponse: Decodable, Sendable {
    let token: String
    let deviceId: String
    let deviceName: String
}

struct RemoteFile: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let size: UInt64
    let sha256: String
    let state: String
    let bytesTransferred: UInt64?
}
struct FileList: Decodable, Sendable { let files: [RemoteFile] }
struct UploadStatus: Decodable, Sendable {
    let id: String
    let offset: UInt64?
    let size: UInt64?
    let state: String?
}
struct UploadCompleted: Decodable, Sendable {
    let id: String
    let name: String
    let size: UInt64
    let state: String
}

struct ErrorBody: Decodable, Sendable {
    let error: String?
    let message: String?
    let offset: UInt64?
}

enum GlassError: LocalizedError, Sendable {
    case invalidAddress
    case certificateUnavailable
    case certificateChanged
    case badResponse
    case server(Int, String)
    case integrity
    case invalidFileName
    case noConnection
    case protocolMismatch
    case tooLarge
    case disk(String)

    var errorDescription: String? {
        switch self {
        case .invalidAddress: "请输入 Windows 显示的局域网 IPv4 地址和端口。"
        case .certificateUnavailable: "未获取到证书。请确认 Windows 程序已启动、IP 和端口正确，两台设备网络互通，并允许本地网络访问。"
        case .certificateChanged: "证书指纹与信任记录不同。连接已中止，请在 Windows 上核对后重新配对。"
        case .badResponse: "Windows 返回了无法识别的响应。"
        case .server(let status, let message): "\(message)（\(status)）"
        case .integrity: "文件 SHA-256 校验失败，请重新传输。"
        case .invalidFileName: "文件名无效，请重命名后重试。"
        case .noConnection: "请先在「连接」中配对 Windows。"
        case .protocolMismatch: "两端协议版本不同，请更新 GlassDrop。"
        case .tooLarge: "文件过大或存储空间不足。"
        case .disk(let message): "无法写入文件：\(message)"
        }
    }
}

enum TransferDirection: String, Codable, Sendable { case sending, receiving }
enum TransferPhase: String, Codable, Sendable {
    case preparing, queued, transferring, verifying, completed, paused, cancelled, failed
    var title: String {
        switch self {
        case .preparing: "正在准备"
        case .queued: "等待传输"
        case .transferring: "正在传输"
        case .verifying: "正在校验"
        case .completed: "已完成"
        case .paused: "已暂停，可重试"
        case .cancelled: "已取消"
        case .failed: "传输失败"
        }
    }
}

struct TransferItem: Identifiable, Sendable {
    let id: UUID
    var name: String
    var direction: TransferDirection
    var size: UInt64
    var transferred: UInt64 = 0
    var phase: TransferPhase = .preparing
    var message: String = ""
    var localURL: URL?
    var remoteID: String?
    var sha256: String = ""
    var computerID: String?
    var startedAt: Date?
    var speedBytesPerSecond: Double = 0
    var acknowledgementPending = false
    var progress: Double { size == 0 ? (phase == .completed ? 1 : 0) : min(1, Double(transferred) / Double(size)) }
    var canRetry: Bool { phase == .failed || phase == .paused }
    var canCancel: Bool { [.preparing, .queued, .transferring, .verifying].contains(phase) }
}

func sizeText(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
}

/// Keep the original connection failure instead of disguising every failure as a missing certificate.
struct CertificateProbeFailure: LocalizedError, Sendable {
    let errorDescription: String?

    init(_ error: Error, host: String, port: Int) {
        let failure = error as NSError
        let address = "\(host):\(port)"
        guard failure.domain == NSURLErrorDomain else {
            errorDescription = "连接 \(address) 失败：\(failure.localizedDescription)（\(failure.domain) / \(failure.code)）"
            return
        }
        let code = URLError.Code(rawValue: failure.code)
        let hint: String
        switch code {
        case .timedOut:
            hint = "连接 \(address) 超时。请在 Windows 防火墙中允许 GlassDrop 通过专用网络，并确认两台设备不在访客 Wi-Fi 或隔离网络。"
        case .cannotConnectToHost:
            hint = "无法连接 \(address)。请保持 Windows 程序打开，核对端口，并允许 GlassDrop 的专用网络防火墙访问。"
        case .notConnectedToInternet, .dataNotAllowed:
            hint = "iPhone 当前无法访问局域网。请在系统设置中允许 GlassDrop 的「本地网络」，连接与电脑互通的 Wi-Fi；如使用 VPN，请检查它是否阻止局域网访问。"
        case .networkConnectionLost:
            hint = "与 \(address) 的连接中断，请保持 Wi-Fi 连接和 Windows 程序运行后重试。"
        case .cannotFindHost, .dnsLookupFailed:
            hint = "未找到 \(address)，请复制 Windows 显示的局域网 IPv4 地址。"
        case .appTransportSecurityRequiresSecureConnection, .secureConnectionFailed,
             .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRejected, .clientCertificateRequired:
            hint = "\(address) 的加密握手未完成，尚未收到可核对的证书。请检查两端的系统日期，并将此错误码用于排查。"
        default:
            hint = "连接 \(address) 失败：\(failure.localizedDescription)"
        }
        errorDescription = "\(hint)（网络错误 \(failure.code)）"
    }
}

func friendlyError(_ error: Error) -> String {
    if error is CancellationError || (error as NSError).code == NSURLErrorCancelled { return "传输已暂停，可点击重试。" }
    if let urlError = error as? URLError {
        switch urlError.code {
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .secureConnectionFailed:
            return "安全连接未建立。请检查证书指纹；Windows 重装后需要重新配对。"
        case .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet, .networkConnectionLost, .timedOut:
            return "连接中断。请保持应用在前台，检查局域网连接后重试。"
        default: break
        }
    }
    return error.localizedDescription
}
