import Foundation

struct Voice: Codable, Identifiable, Sendable {
    let id: String
    let name: String
    let language: String

    static let directory = Bundle.main.resourceURL!.appending(path: "Kokoro")
    static func catalog(in folder: URL) -> [Voice] {
        (try? JSONDecoder().decode([Voice].self, from: Data(contentsOf: folder.appending(path: "voices.json")))) ?? []
    }
}

struct SpeechAudio: Decodable, Sendable {
    struct Word: Decodable, Sendable {
        let location: Int
        let length: Int
        let start: Double
        let highlightStart: Double?
    }
    let audio: Data
    let words: [Word]
}

/// A single private pipe to the bundled inference process. Keep blocking I/O off
/// the main thread and share the warm model between successive sentences.
actor Kokoro {
    private struct Request: Encodable {
        let id: Int
        let text: String
        let voice: String
        let shortPauses: Bool
    }

    struct Reply: Decodable, Sendable {
        let id: Int
        let clip: SpeechAudio?

        private enum Keys: CodingKey { case id, skipped, error }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            id = try fields.decode(Int.self, forKey: .id)
            guard !fields.contains(.error) else { throw CocoaError(.fileReadUnknown) }
            // Only the tokenizer can say a passage is silent. A missing
            // waveform or an empty list of word timings cannot tell us that.
            if try fields.decodeIfPresent(String.self, forKey: .skipped) == "noPhonemes" {
                clip = nil
            } else {
                clip = try SpeechAudio(from: decoder)
            }
        }
    }

    private let directory: URL
    private var worker: Process?
    private var input = Pipe()
    private var output = Pipe()
    private var expiry: Task<Void, Never>?
    private var sequence = 0
    private var cache = [(Request, Reply)]()

    init(directory: URL = Voice.directory) { self.directory = directory }

    func render(_ text: String, voice: String, shortPauses: Bool = false) throws -> Reply {
        try Task.checkCancellation()
        expiry?.cancel()
        defer {
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(90)) } catch { return }
                await self?.unload()
            }
        }
        if let match = cache.last(where: { request, _ in
            request.voice == voice && request.shortPauses == shortPauses && request.text.utf16.elementsEqual(text.utf16)
        }) {
            return match.1
        }
        if worker?.isRunning != true { try launch() }
        sequence += 1
        let request = Request(id: sequence, text: text, voice: voice, shortPauses: shortPauses)
        do {
            var line = try JSONEncoder().encode(request)
            line.append(10)
            try input.fileHandleForWriting.write(contentsOf: line)
            let data = try response()
            let reply = try JSONDecoder().decode(Reply.self, from: data)
            guard reply.id == request.id else { throw CocoaError(.fileReadCorruptFile) }
            cache.append((request, reply))
            if cache.count > 4 { cache.removeFirst() }
            return reply
        } catch {
            if let worker, worker.isRunning { worker.terminate() }
            worker = nil
            throw error
        }
    }

    private func unload() {
        guard !Task.isCancelled else { return }
        cache.removeAll()
        try? input.fileHandleForWriting.close()
        worker = nil
    }

    private func launch() throws {
        input = Pipe()
        output = Pipe()
        let process = Process()
        process.currentDirectoryURL = directory
        process.executableURL = directory.appending(path: "node")
        process.arguments = [directory.appending(path: "synthesize.cjs").path]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        worker = process
    }

    private func response() throws -> Data {
        var data = Data()
        let handle = output.fileHandleForReading
        let deadline = Date().addingTimeInterval(60)
        var descriptor = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while data.count < 32 * 1024 * 1024, deadline > Date() {
            if poll(&descriptor, 1, 1000) == 0 { continue }
            let bytes = handle.availableData
            if bytes.isEmpty { break }
            data.append(bytes)
            if data.last == 10 { return data }
        }
        throw CocoaError(.fileReadUnknown)
    }
}
