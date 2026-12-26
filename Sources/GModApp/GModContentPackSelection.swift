import Foundation

/// Preserve the original document-picker URLs and their grants. Do not
/// search the ZIP's directory or infer which JSON belongs to a pack.
struct GModContentPackSelection: Equatable, Sendable {
    enum SelectionError: Error, CustomStringConvertible {
        case invalidFiles
        var description: String { "Select one content ZIP and optionally one prop physics JSON file." }
    }

    let archive: URL
    let propManifest: URL?

    init(_ files: [URL]) throws {
        let packs = files.filter { $0.pathExtension.lowercased() == "zip" }
        let manifests = files.filter { $0.pathExtension.lowercased() == "json" }
        guard packs.count == 1, manifests.count <= 1,
              packs.count + manifests.count == files.count else {
            throw SelectionError.invalidFiles
        }
        archive = packs[0]
        propManifest = manifests.first
    }

    static func readManifest(_ url: URL, maximumBytes: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        // One extra byte lets the existing loader report a size violation.
        return try handle.read(upToCount: maximumBytes + 1) ?? Data()
    }
}
