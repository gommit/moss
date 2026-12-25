import ControlKit
import Foundation

/// The learned button mapping, kept as JSON.
public struct MappingFile: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    /// The standard mapping if nothing was learned yet or the file cannot be used.
    public func load() -> ControlMapping {
        guard let data = try? Data(contentsOf: url),
              let mapping = try? JSONDecoder().decode(ControlMapping.self, from: data),
              mapping.formatVersion <= ControlMapping.currentFormatVersion
        else { return .standard }
        return mapping
    }

    public func save(_ mapping: ControlMapping) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(mapping).write(to: url, options: .atomic)
    }
}
