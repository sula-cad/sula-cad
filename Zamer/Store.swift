import Foundation

/// Данные лежат в папке приложения: Файлы > На iPhone > Замер > data.
final class Store {
    private let queue = DispatchQueue(label: "zamer.store")
    private let files = FileManager.default
    private let root: URL

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = documents.appendingPathComponent("data", isDirectory: true)
        for name in ["projects", "photos", "blobs", "audio"] {
            try? FileManager.default.createDirectory(at: root.appendingPathComponent(name, isDirectory: true),
                                       withIntermediateDirectories: true)
        }
    }

    private func main(_ work: @escaping () -> Void) {
        DispatchQueue.main.async(execute: work)
    }

    func path(_ folder: String, _ key: String) -> URL? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
        guard ["projects", "photos", "blobs", "audio"].contains(folder), !key.isEmpty,
              key.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return root.appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent(key + (folder == "blobs" ? ".jpg" : folder == "audio" ? ".m4a" : ".json"))
    }

    func put(_ folder: String, _ key: String, _ value: String, done: @escaping (Bool) -> Void) {
        queue.async {
            let data = folder == "blobs" ? Data(base64Encoded: value) : value.data(using: .utf8)
            guard let url = self.path(folder, key), let bytes = data, !bytes.isEmpty else {
                self.main { done(false) }
                return
            }
            do {
                try bytes.write(to: url, options: .atomic)
                self.main { done(true) }
            } catch {
                self.main { done(false) }
            }
        }
    }

    func get(_ folder: String, _ key: String, done: @escaping (String?) -> Void) {
        queue.async {
            guard let url = self.path(folder, key), let data = try? Data(contentsOf: url) else {
                self.main { done(nil) }
                return
            }
            self.main { done(data.base64EncodedString()) }
        }
    }

    func all(_ folder: String, done: @escaping ([String]) -> Void) {
        queue.async {
            let dir = self.root.appendingPathComponent(folder, isDirectory: true)
            let urls = (try? self.files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            let texts = urls.filter { $0.pathExtension == "json" }
                .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            self.main { done(texts) }
        }
    }

    func remove(_ folder: String, _ key: String, done: @escaping () -> Void) {
        queue.async {
            if let url = self.path(folder, key) { try? self.files.removeItem(at: url) }
            self.main { done() }
        }
    }
}
