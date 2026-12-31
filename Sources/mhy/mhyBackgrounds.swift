import Foundation
import mhyStorage

struct mhyVisual: Decodable {
    let id: String

    static let catalog: [mhyVisual] = {
        guard let url = Bundle.module.url(forResource: "visuals", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([mhyVisual].self, from: data)) ?? []
    }()

    var folder: URL { mhyPaths.media.appendingPathComponent(id, isDirectory: true) }
    var backgroundDirectory: URL { folder.appendingPathComponent("Backgrounds", isDirectory: true) }

    // Only entries in the last successful official response are eligible offline.
    // Never enumerate Backgrounds: it may contain previews, old versions or personal files.
    private var manifest: URL { backgroundDirectory.appendingPathComponent("catalog.json") }

    func cachedScenes() -> [mhyScene] {
        guard mhyPaths.contains(manifest),
              let size = try? manifest.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_048_576,
              let data = try? Data(contentsOf: manifest) else { return [] }
        return mhyScene.list(in: data, game: id)
    }

    func saveCatalog(_ data: Data) {
        guard data.count <= 1_048_576, (try? mhyPaths.create(backgroundDirectory)) != nil,
              mhyPaths.contains(manifest, allowMissing: true) else { return }
        try? data.write(to: manifest, options: .atomic)
    }
}

struct mhyScene: Equatable {
    let poster: URL
    let video: URL?
    var name: String { poster.lastPathComponent }

    init?(poster: String, video: String? = nil) {
        guard let url = mhyMediaSource.image(poster) else { return nil }
        self.poster = url
        self.video = video.flatMap(mhyMediaSource.movie)
    }

    private struct Catalog: Decodable {
        struct Payload: Decodable {
            struct Entry: Decodable {
                struct Game: Decodable { let id: String }
                struct Scene: Decodable {
                    struct Resource: Decodable { let url: String? }
                    let background, video: Resource?
                }
                let game: Game
                let backgrounds: [Scene]?
            }
            let game_info_list: [Entry]
        }
        let retcode: Int
        let data: Payload
    }

    static func list(in data: Data, game: String) -> [Self] {
        guard let result = try? JSONDecoder().decode(Catalog.self, from: data), result.retcode == 0,
              let items = result.data.game_info_list.first(where: { $0.game.id == game })?.backgrounds else { return [] }
        var names = Set<String>()
        return items.compactMap { item in
            guard let poster = item.background?.url,
                  let scene = Self(poster: poster, video: item.video?.url),
                  names.insert(scene.name).inserted else { return nil }
            return scene
        }
    }

    static func playlist(_ scenes: [Self], mode: mhyBackgroundMode) -> [Self] {
        switch mode {
        case .preferred:
            return scenes.filter { $0.video != nil } + scenes.filter { $0.video == nil }
        case .dynamic:
            let movies = scenes.filter { $0.video != nil }
            // Some games publish no movie at all. Keep one poster, not a static carousel.
            return movies.isEmpty ? Array(scenes.prefix(1)) : movies
        case .still:
            // A video entry also has a full-resolution still poster.
            return scenes
        }
    }

    // Keep API order and wrap within the current version, not through historical cache files.
    static func rotation(_ scenes: [Self], after previous: String?) -> [Self] {
        guard let index = scenes.firstIndex(where: { $0.name == previous }) else { return scenes }
        return Array(scenes.dropFirst(index + 1)) + scenes.prefix(index + 1)
    }
}

enum mhyMediaSource {
    private static func resource(_ value: String, extensions: Set<String>) -> URL? {
        guard let url = URL(string: value), url.scheme == "https", url.port == nil,
              url.user == nil, url.password == nil,
              ["launcher-webstatic.mihoyo.com", "launcher-webstatic.hoyoverse.com"].contains(url.host ?? ""),
              extensions.contains(url.pathExtension.lowercased()),
              !url.lastPathComponent.hasPrefix("."), !url.lastPathComponent.contains("/"),
              !url.lastPathComponent.contains("\\") else { return nil }
        return url
    }

    static func image(_ value: String) -> URL? {
        resource(value, extensions: ["webp", "jpg", "jpeg", "png", "gif"])
    }

    static func movie(_ value: String) -> URL? { resource(value, extensions: ["webm"]) }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: Delegate(), delegateQueue: nil)
    }()

    private static let movieLimit: Int64 = 64 * 1024 * 1024

    private final class Delegate: NSObject, URLSessionDownloadDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if max(totalBytesWritten, totalBytesExpectedToWrite) > movieLimit { downloadTask.cancel() }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {}
    }

    private static func validMovie(_ file: URL) -> Bool {
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize, size > 4, size <= movieLimit,
              let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data([0x1a, 0x45, 0xdf, 0xa3]) // EBML
    }

    static func cachedMovie(_ url: URL, in folder: URL, online: Bool) async -> URL? {
        guard movie(url.absoluteString) != nil, !Task.isCancelled else { return nil }
        let file = folder.appendingPathComponent(url.lastPathComponent, isDirectory: false)
        if mhyPaths.contains(file), validMovie(file) { return file }
        guard online, mhyPaths.contains(file, allowMissing: true),
              let (temporary, response) = try? await session.download(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType == "video/webm",
              validMovie(temporary), !Task.isCancelled, (try? mhyPaths.create(folder)) != nil,
              mhyPaths.contains(file, allowMissing: true) else { return nil }
        do {
            try FileManager.default.moveItem(at: temporary, to: file)
            return file
        } catch { return nil }
    }
}
