import Foundation

/// Length-prefixed JSON frames (4-byte big-endian length + UTF-8 JSON) over an L2CAP channel's streams.
/// The streams run on their own thread; frames and close events are handed to the callbacks on that thread.
final class FramePipe: NSObject, StreamDelegate {
    private let input: InputStream
    private let output: OutputStream
    private let onFrame: ([String: Any]) -> Void
    private let onClose: (String) -> Void
    private var inBuf = Data()
    private var outBuf = Data()
    private var thread: Thread?
    private var closed = false

    static let maxFrame = 64 * 1024

    init(input: InputStream, output: OutputStream,
         onFrame: @escaping ([String: Any]) -> Void, onClose: @escaping (String) -> Void) {
        self.input = input
        self.output = output
        self.onFrame = onFrame
        self.onClose = onClose
        super.init()
    }

    func start() {
        let t = Thread { self.run() }
        t.name = "l2cap"
        thread = t
        t.start()
    }

    /// Closes without calling onClose.
    func close() {
        closed = true
    }

    func send(_ obj: [String: Any]) throws {
        let json = try JSONSerialization.data(withJSONObject: obj)
        var frame = Data()
        let n = UInt32(json.count).bigEndian
        withUnsafeBytes(of: n) { frame.append(contentsOf: $0) }
        frame.append(json)
        guard let thread, !closed else { return }
        perform(#selector(enqueue(_:)), on: thread, with: frame, waitUntilDone: false)
    }

    private func run() {
        input.delegate = self
        output.delegate = self
        input.schedule(in: .current, forMode: .default)
        output.schedule(in: .current, forMode: .default)
        input.open()
        output.open()
        while !closed {
            _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.5))
        }
        input.close()
        output.close()
        input.remove(from: .current, forMode: .default)
        output.remove(from: .current, forMode: .default)
    }

    private func shutdown(_ reason: String) {
        guard !closed else { return }
        closed = true
        onClose(reason)
    }

    @objc private func enqueue(_ d: Data) {
        outBuf.append(d)
        flush()
    }

    private func flush() {
        while !outBuf.isEmpty && output.hasSpaceAvailable {
            let n = outBuf.withUnsafeBytes { p -> Int in
                guard let base = p.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return output.write(base, maxLength: p.count)
            }
            if n < 0 { return shutdown("Write failed") }
            if n == 0 { return }
            outBuf = Data(outBuf.dropFirst(n))
        }
    }

    func stream(_ s: Stream, handle e: Stream.Event) {
        if e.contains(.hasBytesAvailable) { readAvailable() }
        if e.contains(.hasSpaceAvailable) { flush() }
        if e.contains(.errorOccurred) { shutdown(s.streamError?.localizedDescription ?? "Connection error") }
        if e.contains(.endEncountered) { shutdown("The SIM phone closed the link") }
    }

    private func readAvailable() {
        var buf = [UInt8](repeating: 0, count: 4096)
        while input.hasBytesAvailable {
            let n = input.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            inBuf.append(buf, count: n)
        }
        parseFrames()
    }

    /// Unit tests feed bytes here directly instead of through a stream.
    func feedForTesting(_ d: Data) {
        inBuf.append(d)
        parseFrames()
    }

    private func parseFrames() {
        while inBuf.count >= 4 {
            let h = [UInt8](inBuf.prefix(4))
            let len = Int(h[0]) << 24 | Int(h[1]) << 16 | Int(h[2]) << 8 | Int(h[3])
            guard len >= 1 && len <= FramePipe.maxFrame else { return shutdown("Bad frame size \(len)") }
            guard inBuf.count >= 4 + len else { break }
            let body = Data(inBuf.dropFirst(4).prefix(len))
            inBuf = Data(inBuf.dropFirst(4 + len))
            guard let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
                return shutdown("Bad frame from the SIM phone")
            }
            onFrame(obj)
        }
    }
}
