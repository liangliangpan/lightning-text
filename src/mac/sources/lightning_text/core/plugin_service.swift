import Foundation

/// One connection per request. Closing the connection also cancels the task.
@objc(LTPluginService) protocol PluginService {
    func perform(_ payload: Data, reply: @escaping (Data) -> Void)
}

enum PluginLimits {
    static let request = 10 * 1024 * 1024
    static let response = 10 * 1024 * 1024
    static let timeout: TimeInterval = 30
}
