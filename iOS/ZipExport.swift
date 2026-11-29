import Foundation

/// Zips files for sharing, split into parts of at most `maxBytes` each ("name.zip", or "name-1of3.zip", …).
///
/// Files are grouped, zipped, and any zip that comes out too large is split again: a group in halves, a single
/// file by its lines. Every part is a normal zip that opens on its own.
enum ZipExport {
    static let maxBytes: Int64 = 30 * 1_000_000

    enum ZipError: LocalizedError {
        case nothing
        case tooLarge(String)
        var errorDescription: String? {
            switch self {
            case .nothing: return "Nothing to export."
            case .tooLarge(let name): return "\(name) cannot be cut below 30 MB."
            }
        }
    }

    /// `files`: what goes into the export (each keeps its name). Blocking; call off the main thread.
    static func make(_ files: [URL], name: String, maxBytes: Int64 = ZipExport.maxBytes) throws -> [URL] {
        let fm = FileManager.default
        let sources = files.filter { fm.fileExists(atPath: $0.path) }
        guard !sources.isEmpty else { throw ZipError.nothing }
        let work = fm.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // first guess: text compresses about 3x, so ~3x the limit of raw data per part
        var groups: [[URL]] = []
        var current: [URL] = []
        var currentSize: Int64 = 0
        for f in sources.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let size = Self.size(f)
            if !current.isEmpty && currentSize + size > maxBytes * 3 {
                groups.append(current)
                current = []
                currentSize = 0
            }
            current.append(f)
            currentSize += size
        }
        if !current.isEmpty { groups.append(current) }

        var zips: [URL] = []
        var pending = groups
        var counter = 0
        while !pending.isEmpty {
            let group = pending.removeFirst()
            counter += 1
            let zip = try zipGroup(group, in: work, tag: counter)
            if Self.size(zip) <= maxBytes {
                zips.append(zip)
                continue
            }
            try? fm.removeItem(at: zip)
            if group.count > 1 {
                let half = group.count / 2
                pending.insert(contentsOf: [Array(group[..<half]), Array(group[half...])], at: 0)
            } else {
                let pieces = try splitByLines(group[0], into: work)
                guard pieces.count > 1 else { throw ZipError.tooLarge(group[0].lastPathComponent) }
                pending.insert(contentsOf: pieces.map { [$0] }, at: 0)
            }
        }

        // final names, in order
        let out = fm.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        for old in (try? fm.contentsOfDirectory(at: out, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix(name) {
            try? fm.removeItem(at: old)      // an earlier export of the same thing
        }
        var result: [URL] = []
        for (i, z) in zips.enumerated() {
            let fileName = zips.count == 1 ? "\(name).zip" : "\(name)-\(i + 1)of\(zips.count).zip"
            let dest = out.appendingPathComponent(fileName)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: z, to: dest)
            result.append(dest)
        }
        return result
    }

    static func size(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// one zip of these files (hard links into a folder, zipped by the system)
    private static func zipGroup(_ files: [URL], in work: URL, tag: Int) throws -> URL {
        let fm = FileManager.default
        let folder = work.appendingPathComponent("part\(tag)", isDirectory: true)
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for f in files {
            let dest = folder.appendingPathComponent(f.lastPathComponent)
            if (try? fm.linkItem(at: f, to: dest)) == nil { try fm.copyItem(at: f, to: dest) }
        }
        let zip = work.appendingPathComponent("part\(tag).zip")
        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [.forUploading], error: &coordinatorError) { zipped in
            do {
                try? fm.removeItem(at: zip)
                try fm.copyItem(at: zipped, to: zip)
            } catch {
                copyError = error
            }
        }
        try? fm.removeItem(at: folder)
        if let e = coordinatorError ?? copyError { throw e }
        return zip
    }

    /// cuts a text file in two at a line break ("name.part1.ext", "name.part2.ext"); a CSV's header goes into both
    static func splitByLines(_ url: URL, into work: URL) throws -> [URL] {
        let data = try Data(contentsOf: url)
        guard data.count > 1 else { return [url] }
        let newline = UInt8(ascii: "\n")
        var cut = data.count / 2
        while cut < data.count && data[data.startIndex + cut] != newline { cut += 1 }
        guard cut < data.count - 1 else { return [url] }
        let first = data.prefix(cut + 1)
        var second = data.suffix(from: data.startIndex + cut + 1)
        if url.pathExtension == "csv", let end = data.firstIndex(of: newline) {
            var withHeader = Data(data[data.startIndex...end])
            withHeader.append(second)
            second = withHeader[withHeader.startIndex...]
        }
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let dir = work.appendingPathComponent("split-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let a = dir.appendingPathComponent(ext.isEmpty ? "\(base).a" : "\(base).a.\(ext)")
        let b = dir.appendingPathComponent(ext.isEmpty ? "\(base).b" : "\(base).b.\(ext)")
        try Data(first).write(to: a)
        try Data(second).write(to: b)
        return [a, b]
    }
}
