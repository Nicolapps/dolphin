import Foundation
import Python

/// The embedded CPython interpreter that runs yt-dlp.
///
/// Python runs on a thread of its own, started by `start(cacheDirectory:)`, which takes jobs one
/// at a time from a queue. The Python side is `python/dolphin_bridge.py`; it reports back through
/// C callbacks whose addresses it gets at startup: events (as JSON) go to `onEvent`, and
/// JavaScript that yt-dlp needs to run (YouTube's challenges) goes to `JavaScriptEngine`.
nonisolated final class PythonRuntime: @unchecked Sendable {
    static let shared = PythonRuntime()

    /// Receives each event from Python as JSON, on the Python thread. Set before `start`.
    var onEvent: (@Sendable (Data) -> Void)?

    private let condition = NSCondition()
    private var pendingJobs: [(id: String, code: String)] = []
    private var runningJobID: String?
    private var started = false
    private var ready = false

    private init() {}

    /// Starts the interpreter, once.
    func start(cacheDirectory: URL) {
        condition.lock()
        defer { condition.unlock() }
        guard !started else { return }
        started = true

        let thread = Thread { [self] in
            initializeInterpreter(cacheDirectory: cacheDirectory)
            runJobs()
        }
        thread.name = "Python"
        // Python, and JavaScriptCore when yt-dlp runs YouTube's player script (megabytes of
        // JavaScript) through a recursive-descent parser, both run on this thread: give it more
        // than the 512 KB secondary threads get by default.
        thread.stackSize = 16 << 20
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// Queues a job for `dolphin_bridge.run`. Its events carry its `id`.
    func run(job: [String: Any]) {
        guard let id = job["id"] as? String,
              let data = try? JSONSerialization.data(withJSONObject: job) else { return }
        let code = "import dolphin_bridge\ndolphin_bridge.run('\(data.base64EncodedString())')\n"
        condition.lock()
        pendingJobs.append((id, code))
        condition.signal()
        condition.unlock()
    }

    /// Cancels a job: drops it if it hasn't started, or asks yt-dlp to stop it. Returns whether
    /// the job was still queued, in which case no event will follow.
    @discardableResult
    func cancel(jobID: String) -> Bool {
        condition.lock()
        if let index = pendingJobs.firstIndex(where: { $0.id == jobID }) {
            pendingJobs.remove(at: index)
            condition.unlock()
            return true
        }
        let isRunning = ready && runningJobID == jobID
        condition.unlock()

        if isRunning {
            // Takes the GIL from another thread: yt-dlp releases it whenever it waits on the
            // network, so this doesn't wait long. The job stops at its next progress update.
            DispatchQueue.global(qos: .userInitiated).async {
                let gil = PyGILState_Ensure()
                PyRun_SimpleStringFlags("import dolphin_bridge\ndolphin_bridge.cancel('\(jobID)')\n", nil)
                PyGILState_Release(gil)
            }
        }
        return false
    }

    // MARK: - The Python thread

    private func initializeInterpreter(cacheDirectory: URL) {
        let bundle = Bundle.main
        let resources = bundle.resourceURL!
        #if os(macOS)
        // The standard library stays inside the embedded framework on macOS.
        let pythonHome = bundle.privateFrameworksURL!.appending(path: "Python.framework/Versions/3.14")
        #else
        let pythonHome = bundle.bundleURL.appending(path: "python")
        #endif
        let appPackages = resources.appending(path: "app_packages")

        setenv("PYTHONHOME", pythonHome.path, 1)
        setenv("PYTHONPATH", [resources.appending(path: "app").path, appPackages.path].joined(separator: ":"), 1)
        // The bundle is read-only: no .pyc files next to the sources.
        setenv("PYTHONDONTWRITEBYTECODE", "1", 1)
        setenv("PYTHONUTF8", "1", 1)
        setenv("PYTHONNOUSERSITE", "1", 1)
        setenv("PYTHONUNBUFFERED", "1", 1)
        // OpenSSL finds no CA certificates on iOS; certifi's are bundled.
        setenv("SSL_CERT_FILE", appPackages.appending(path: "certifi/cacert.pem").path, 1)

        Py_Initialize()

        let config: [String: Any] = ["cache_dir": cacheDirectory.path]
        let configData = (try? JSONSerialization.data(withJSONObject: config)) ?? Data("{}".utf8)
        let setup = """
            import dolphin_bridge
            dolphin_bridge.setup(\(Self.address(of: Self.emitCallback)), \(Self.address(of: Self.evaluateJavaScriptCallback)), \
            \(Self.address(of: Self.freeStringCallback)), '\(configData.base64EncodedString())')

            """
        if PyRun_SimpleStringFlags(setup, nil) != 0 {
            // The traceback went to stderr, which shows in Xcode's console.
            emitFailure("Python couldn't load yt-dlp. See the app's console output for details.")
        }

        // Release the GIL: each job takes it with PyGILState_Ensure, so that another thread can
        // take it too (to cancel a job).
        _ = PyEval_SaveThread()
        condition.lock()
        ready = true
        condition.unlock()
    }

    private func runJobs() {
        while true {
            condition.lock()
            while pendingJobs.isEmpty {
                condition.wait()
            }
            let job = pendingJobs.removeFirst()
            runningJobID = job.id
            condition.unlock()

            let gil = PyGILState_Ensure()
            // dolphin_bridge.run reports its own errors as events; this only fails if Python
            // itself is broken.
            if PyRun_SimpleStringFlags(job.code, nil) != 0 {
                emitFailure("Python failed to run the job.", jobID: job.id)
            }
            PyGILState_Release(gil)

            condition.lock()
            runningJobID = nil
            condition.unlock()
        }
    }

    private func emitFailure(_ message: String, jobID: String? = nil) {
        let event: [String: Any] = ["job": jobID ?? NSNull(), "type": jobID == nil ? "failed" : "error", "message": message]
        if let data = try? JSONSerialization.data(withJSONObject: event) {
            onEvent?(data)
        }
    }

    // MARK: - Callbacks for Python (through ctypes)

    private static func address<T>(of function: T) -> Int {
        unsafeBitCast(function, to: Int.self)
    }

    /// emit(json)
    private static let emitCallback: @convention(c) (UnsafePointer<CChar>?) -> Void = { json in
        guard let json else { return }
        PythonRuntime.shared.onEvent?(Data(bytes: json, count: strlen(json)))
    }

    /// eval_js(script) -> {"output": "..."} or {"error": "..."}, as a string from strdup.
    private static let evaluateJavaScriptCallback: @convention(c) (UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? = { script in
        guard let script else { return nil }
        let result = JavaScriptEngine.evaluate(String(cString: script))
        let data = (try? JSONSerialization.data(withJSONObject: result)) ?? Data(#"{"error": "unencodable result"}"#.utf8)
        return UnsafeMutableRawPointer(strdup(String(decoding: data, as: UTF8.self)))
    }

    /// free_string(pointer), for the strings eval_js returns.
    private static let freeStringCallback: @convention(c) (UnsafeMutableRawPointer?) -> Void = { pointer in
        free(pointer)
    }
}
