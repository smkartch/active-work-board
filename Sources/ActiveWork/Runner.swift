import Foundation

/// Runs shell commands for the app. A GUI app does not get the user's shell PATH or environment,
/// so every command runs as `/bin/zsh -l -c "<shellInit>; <command>"`. shellInit comes from the private deploy config.
enum Shell {
    struct Result {
        let code: Int32
        let out: String
        let err: String
    }

    /// Runs a command to the end and returns its output. For short commands only.
    static func run(_ command: String, cwd: String? = nil, shellInit: String = "", timeout: TimeInterval = 120) async -> Result {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-l", "-c", shellInit.isEmpty ? command : "\(shellInit)\n\(command)"]
            if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
            let out = Pipe(), err = Pipe()
            p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
            final class Buf: @unchecked Sendable { var out = Data(); var err = Data(); let lock = NSLock() }
            let buf = Buf()
            out.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; buf.lock.lock(); buf.out.append(d); buf.lock.unlock() }
            err.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; buf.lock.lock(); buf.err.append(d); buf.lock.unlock() }
            p.terminationHandler = { proc in
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                buf.lock.lock()
                buf.out.append(out.fileHandleForReading.readDataToEndOfFile())
                buf.err.append(err.fileHandleForReading.readDataToEndOfFile())
                let r = Result(code: proc.terminationStatus, out: String(decoding: buf.out, as: UTF8.self), err: String(decoding: buf.err, as: UTF8.self))
                buf.lock.unlock()
                cont.resume(returning: r)
            }
            do { try p.run() } catch {
                cont.resume(returning: Result(code: -1, out: "", err: "Could not start zsh: \(error.localizedDescription)"))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        }
    }
}

/// A long command whose output streams line by line. Used for deploy steps and for background Claude runs.
final class StreamingProcess {
    private let process = Process()
    private var buffer = Data()
    var onLine: ((String) -> Void)?
    var onExit: ((Int32) -> Void)?

    init(executable: String, arguments: [String], cwd: String?, environment: [String: String]? = nil) {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        if let environment { process.environment = environment }
    }

    /// The process's stdin, when the caller wants to write to it (the refine chat does).
    private(set) var input: FileHandle?

    func start(keepStdinOpen: Bool = false) throws {
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        if keepStdinOpen {
            let inPipe = Pipe()
            process.standardInput = inPipe
            input = inPipe.fileHandleForWriting
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            self?.consume(d)
        }
        process.terminationHandler = { [weak self] p in
            pipe.fileHandleForReading.readabilityHandler = nil
            if let self {
                self.consume(pipe.fileHandleForReading.readDataToEndOfFile())
                if !self.buffer.isEmpty { let rest = String(decoding: self.buffer, as: UTF8.self); self.buffer.removeAll(); self.emit(rest) }
                let code = p.terminationStatus
                DispatchQueue.main.async { self.onExit?(code) }
            }
        }
        try process.run()
    }

    func write(_ line: String) {
        guard let input, let data = (line + "\n").data(using: .utf8) else { return }
        try? input.write(contentsOf: data)
    }

    func closeInput() { try? input?.close() }

    var isRunning: Bool { process.isRunning }

    func terminate() { if process.isRunning { process.interrupt(); process.terminate() } }

    private func consume(_ d: Data) {
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            emit(String(decoding: lineData, as: UTF8.self))
        }
    }

    private func emit(_ line: String) {
        DispatchQueue.main.async { [weak self] in self?.onLine?(line) }
    }
}
