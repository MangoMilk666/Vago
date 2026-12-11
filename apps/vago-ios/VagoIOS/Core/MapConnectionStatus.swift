import SwiftUI

/// 联网状态：区分设备断网与服务端无法连接。
enum MapConnectionStatus: Equatable {
    case connecting
    case online
    case networkDisconnected
    case serverUnavailable

    var title: String {
        switch self {
        case .connecting: "正在连接"
        case .online: "网络正常"
        case .networkDisconnected: "网络断开"
        case .serverUnavailable: "离线模式"
        }
    }

    var symbol: String {
        switch self {
        case .connecting: "arrow.triangle.2.circlepath"
        case .online: "wifi"
        case .networkDisconnected: "wifi.slash"
        case .serverUnavailable: "exclamationmark.icloud"
        }
    }

    var detail: String {
        switch self {
        case .connecting: "正在确认服务端连接"
        case .online: "已连接 Vago 服务端"
        case .networkDisconnected: "手机当前没有网络"
        case .serverUnavailable: "手机已联网，暂时无法连接服务端"
        }
    }

    var tint: Color {
        switch self {
        case .connecting: .secondary
        case .online: .green
        case .networkDisconnected, .serverUnavailable: .orange
        }
    }
}
