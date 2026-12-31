import Foundation

struct SavedLUT: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var isLog: Bool
}

/// Власні LUT лежать у папці застосунку, поруч — список з назвами.
final class LUTStore {
    private let folder: URL
    private(set) var items: [SavedLUT] = []
    private var cache: [String: CubeLUT] = [:]

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "LUT")) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: index) { items = (try? JSONDecoder().decode([SavedLUT].self, from: data)) ?? [] }
    }

    private var index: URL { folder.appending(path: "index.json") }
    private func file(_ id: String) -> URL { folder.appending(path: id + ".cube") }
    private func save() { try? JSONEncoder().encode(items).write(to: index, options: .atomic) }

    func add(from url: URL) throws -> SavedLUT {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard data.count < 80_000_000, let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { throw LUTError("Не вдалося прочитати файл.") }
        let lut = try CubeLUT.parse(text)
        let name = url.deletingPathExtension().lastPathComponent
        let item = SavedLUT(id: UUID().uuidString, name: name, isLog: name.localizedCaseInsensitiveContains("log"))
        try data.write(to: file(item.id), options: .atomic)
        cache[item.id] = lut
        items.append(item); save()
        return item
    }

    func load(_ id: String) -> CubeLUT? {
        if let lut = cache[id] { return lut }
        guard let data = try? Data(contentsOf: file(id)), let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              let lut = try? CubeLUT.parse(text) else { return nil }
        cache[id] = lut
        return lut
    }

    func setLog(_ id: String, _ value: Bool) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].isLog = value; save()
    }

    func remove(_ id: String) {
        items.removeAll { $0.id == id }; cache[id] = nil; save()
        try? FileManager.default.removeItem(at: file(id))
    }
}
