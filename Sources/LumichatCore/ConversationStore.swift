import Foundation

public protocol ConversationStoring: Sendable {
    func loadAll() -> [Conversation]
    func saveAll(_ conversations: [Conversation]) throws
}

/// Minimální úložiště: jeden JSON soubor v Application Support.
/// Pro osobní chat s desítkami/stovkami konverzací je rychlejší a průhlednější než databáze
/// a odpadá potřeba dalších závislostí. Zápis je atomický (nepoškodí soubor při výpadku).
/// Přejmenování aplikace LocalAIChat -> Lumichat: přesune celou podporu jedním tahem (konverzace, MCP config i cache modelů).
public enum LegacyFolderMigration {
    public static func migrateIfNeeded() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let old = base.appendingPathComponent("LocalAIChat")
        let new = base.appendingPathComponent("Lumichat")
        guard FileManager.default.fileExists(atPath: old.path),
              !FileManager.default.fileExists(atPath: new.path) else { return }
        try? FileManager.default.moveItem(at: old, to: new)
    }
}

public final class JSONConversationStore: ConversationStoring, @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            LegacyFolderMigration.migrateIfNeeded()
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.fileURL = support.appendingPathComponent("Lumichat/conversations.json")
        }
    }

    public func loadAll() -> [Conversation] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let conversations = (try? decoder.decode([Conversation].self, from: data)) ?? []
        return conversations.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func saveAll(_ conversations: [Conversation]) throws {
        lock.lock(); defer { lock.unlock() }
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        // Bez prettyPrinted: ukládá se při každém kroku běhu, kompaktní JSON je menší a rychlejší.
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(conversations)
        try data.write(to: fileURL, options: [.atomic])
    }
}

/// Ukládá binární přílohy (obrázky) jako soubory v Application Support/Lumichat/attachments/.
public final class AttachmentStore: @unchecked Sendable {
    public let baseDirectory: URL

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            LegacyFolderMigration.migrateIfNeeded()
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.baseDirectory = support.appendingPathComponent("Lumichat")
        }
    }

    public var attachmentsDirectory: URL {
        baseDirectory.appendingPathComponent("attachments")
    }

    /// Uloží data a vrátí relativní název souboru pro StoredAttachment.storedFileName.
    public func save(data: Data, extension ext: String) throws -> String {
        try FileManager.default.createDirectory(at: attachmentsDirectory, withIntermediateDirectories: true)
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let name = "\(UUID().uuidString).\(cleanExt.isEmpty ? "bin" : cleanExt)"
        try data.write(to: attachmentsDirectory.appendingPathComponent(name), options: [.atomic])
        return "attachments/\(name)"
    }

    public func data(for attachment: StoredAttachment) -> Data? {
        guard let relative = attachment.storedFileName else { return nil }
        return try? Data(contentsOf: baseDirectory.appendingPathComponent(relative))
    }
}
