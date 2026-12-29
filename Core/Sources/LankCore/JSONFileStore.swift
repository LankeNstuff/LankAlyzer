import Foundation

/// Small JSON files, read and written in order on one background queue.
public final class JSONFileStore: @unchecked Sendable {
    private let directory: URL
    private let queue = DispatchQueue(label: "LankAlyzer.store", qos: .utility)
    /// Files that exist but could not be read, for example before the first unlock. Writing would destroy them. Queue only.
    private var readOnly: Set<String> = []

    public init(directory: URL) { self.directory = directory }

    private func url(_ name: String) -> URL { directory.appendingPathComponent(name + ".json") }

    /// nil when there is nothing usable. A damaged file is kept next to the original as ".bak".
    public func load<T: Decodable & Sendable>(_ type: T.Type, named name: String) async -> T? {
        await withCheckedContinuation { c in
            queue.async { c.resume(returning: self.read(type, name)) }
        }
    }

    private func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        let file = url(name), fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return nil }
        guard let data = try? Data(contentsOf: file) else { readOnly.insert(name); return nil }
        readOnly.remove(name)
        if let v = try? JSONDecoder().decode(type, from: data) { return v }
        let bak = file.appendingPathExtension("bak")
        try? fm.removeItem(at: bak)
        try? fm.moveItem(at: file, to: bak)
        return nil
    }

    public func save<T: Encodable & Sendable>(_ value: T, named name: String) {
        queue.async {
            guard !self.readOnly.contains(name), let data = try? JSONEncoder().encode(value) else { return }
            try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            try? data.write(to: self.url(name), options: .atomic)
        }
    }

    /// Returns once everything saved so far is on disk.
    public func flush() async {
        await withCheckedContinuation { c in queue.async { c.resume() } }
    }
}
