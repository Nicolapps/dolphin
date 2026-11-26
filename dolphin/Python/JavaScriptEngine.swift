import Foundation
import JavaScriptCore

/// Runs the JavaScript that yt-dlp needs, in place of the Deno or Node subprocess it uses on a
/// desktop.
///
/// yt-dlp hands over a self-contained script (its YouTube challenge solver, the player code to
/// solve against and the challenges) that prints a JSON result with `console.log`. The solver
/// needs nothing but plain ECMAScript, so a bare `JSContext` with a `console.log` that collects
/// the output is all it takes. See `python/dolphin_jsc.py` for the other side.
nonisolated enum JavaScriptEngine {
    /// Returns `["output": <everything logged, one line per call>]`, or `["error": <message>]`.
    static func evaluate(_ script: String) -> [String: String] {
        guard let context = JSContext() else {
            return ["error": "Couldn't create a JavaScript context"]
        }
        context.name = "yt-dlp"

        nonisolated final class Output {
            var lines: [String] = []
            var error: String?
        }
        let output = Output()

        let log: @convention(block) () -> Void = {
            let arguments = (JSContext.currentArguments() as? [JSValue]) ?? []
            output.lines.append(arguments.map { $0.toString() ?? "" }.joined(separator: " "))
        }
        // A block passed as `Any` would arrive as an opaque Swift value: bridge it as an ObjC block.
        let logFunction = unsafeBitCast(log, to: AnyObject.self)
        let console = JSValue(newObjectIn: context)
        console?.setObject(logFunction, forKeyedSubscript: "log" as NSString)
        console?.setObject(logFunction, forKeyedSubscript: "error" as NSString)
        context.setObject(console, forKeyedSubscript: "console" as NSString)

        context.exceptionHandler = { _, exception in
            guard let exception else { return }
            var message = exception.toString() ?? "Unknown JavaScript error"
            if let stack = exception.objectForKeyedSubscript("stack"), stack.isString, let trace = stack.toString() {
                message += "\n" + trace
            }
            output.error = message
        }

        context.evaluateScript(script)

        if let error = output.error {
            return ["error": error]
        }
        return ["output": output.lines.joined(separator: "\n")]
    }
}
