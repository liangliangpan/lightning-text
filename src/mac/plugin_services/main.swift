import Foundation

final class Listener: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let job = Job()
        connection.exportedInterface = NSXPCInterface(with: PluginService.self)
        connection.exportedObject = job
        connection.invalidationHandler = { job.cancel() }
        connection.interruptionHandler = { job.cancel() }
        connection.resume()
        return true
    }
}

final class Job: NSObject, PluginService {
    private let worker = Worker()
    private let queue = DispatchQueue(label: "plugin.service")
    private var pending: ((Data) -> Void)?
    private var finished = false

    func perform(_ payload: Data, reply: @escaping (Data) -> Void) {
        queue.async { [self] in
            guard !self.finished, self.pending == nil else { reply(Data()); return }
            self.pending = reply
            self.queue.asyncAfter(deadline: .now() + PluginLimits.timeout) { [weak self] in
                self?.finish(["error": "TIMEOUT"])
            }
            self.worker.start(payload) { [weak self] result in
                self?.queue.async { [weak self] in self?.finish(result) }
            }
        }
    }

    private func finish(_ result: [String: Any]) {
        guard !finished else { return }
        finished = true
        worker.cancel()
        pending?((try? JSONSerialization.data(withJSONObject: result)) ?? Data())
        pending = nil
    }
    func cancel() { queue.async { self.finish(["error": "CANCELLED"]) } }
}

let delegate = Listener()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
