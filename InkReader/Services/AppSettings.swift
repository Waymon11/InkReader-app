import Foundation
import SwiftUI

// 配置状态的 Observable 包装：地址变更时通知界面切换（配置页 <-> 书架页）
final class AppSettings: ObservableObject {
    @Published var configured: Bool = Config.shared.isConfigured

    func saveBaseURL(_ raw: String) {
        Config.shared.baseURL = raw
        configured = Config.shared.isConfigured
    }
}
