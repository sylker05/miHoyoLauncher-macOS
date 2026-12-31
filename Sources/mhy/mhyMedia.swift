import mhyStorage
import SwiftUI

@MainActor
final class mhyMedia: ObservableObject {
    private let catalog: [mhyVisual]

    init(catalog: [mhyVisual] = mhyVisual.catalog) {
        self.catalog = catalog
    }

    struct Backdrop {
        let scene: mhyScene
        let file: URL
        let image: NSImage
    }

    struct Selection: Equatable {
        let id = UUID()
        let game: Int
        let previous: String?
        let mode: mhyBackgroundMode
    }

    @Published private(set) var background: Backdrop?
    @Published private(set) var available: [mhyScene] = []
    @Published private(set) var info: mhyGameInfo?
    @Published private(set) var banners: [String: NSImage] = [:]
    @Published private(set) var selection: Selection?
    @Published private var entries: [String: CatalogGame] = [:]

    struct Resource: Decodable, Equatable { let url: String; let link: String? }
    struct Display: Decodable {
        let background, top_left_logo, icon, thumbnail: Resource?
    }
    struct CatalogGame: Decodable {
        struct Reservation: Decodable { let link: String? }
        let id: String
        let display: Display
        let reservation: Reservation?

        // A pre-release game may have a promotional thumbnail but no news feed yet.
        var promotion: Resource? {
            guard let thumbnail = display.thumbnail, mhyMediaSource.image(thumbnail.url) != nil else { return nil }
            let link = [thumbnail.link, reservation?.link].compactMap { $0 }.first {
                guard let url = URL(string: $0) else { return false }
                return url.scheme == "https" && url.host != nil && url.user == nil && url.password == nil
            }
            return Resource(url: thumbnail.url, link: link)
        }
    }
    private struct GameList: Decodable {
        struct Payload: Decodable { let games: [CatalogGame] }
        let data: Payload
    }
    struct Content: Decodable {
        struct Payload: Decodable {
            struct News: Decodable {
                struct Slide: Decodable { let id: String; let image: Resource }
                let banners: [Slide]
                let posts: [mhyGameInfo.mhyPost]
            }
            let content: News
        }
        let data: Payload
    }

    private static func api(_ endpoint: String, id: String? = nil) async -> Data? {
        var url = URLComponents(string: "https://hyp-api.mihoyo.com/hyp/hyp-connect/api/" + endpoint)!
        url.queryItems = [URLQueryItem(name: "launcher_id", value: "jGHBHlcOq1"),
                          URLQueryItem(name: "language", value: "zh-cn")]
        if let id { url.queryItems?.append(URLQueryItem(name: "game_id", value: id)) }
        guard let (data, response) = try? await mhyMediaSource.session.data(from: url.url!),
              (response as? HTTPURLResponse)?.statusCode == 200, !Task.isCancelled else { return nil }
        return data
    }

    static func image(_ url: URL, in folder: URL) async -> NSImage? {
        let file = folder.appendingPathComponent(url.lastPathComponent, isDirectory: false)
        guard mhyMediaSource.image(url.absoluteString) != nil, !Task.isCancelled,
              mhyPaths.contains(file, allowMissing: true) else { return nil }
        if let image = NSImage(contentsOf: file) { return image }
        guard let (data, response) = try? await mhyMediaSource.session.data(from: url),
              !Task.isCancelled, (response as? HTTPURLResponse)?.statusCode == 200,
              data.count < 32 * 1024 * 1024, let image = NSImage(data: data) else { return nil }
        if (try? mhyPaths.create(folder)) != nil, mhyPaths.contains(file, allowMissing: true) {
            try? data.write(to: file, options: .atomic)
        }
        return image
    }

    static func isBackdrop(_ image: NSImage) -> Bool {
        image.representations.contains {
            $0.pixelsWide >= 1280 && $0.pixelsHigh >= 720 && $0.pixelsWide > $0.pixelsHigh
        }
    }

    private func cached(_ scene: mhyScene, entry: mhyVisual) -> Backdrop? {
        let file = entry.backgroundDirectory.appendingPathComponent(scene.name, isDirectory: false)
        guard mhyPaths.contains(file), let image = NSImage(contentsOf: file), Self.isBackdrop(image) else { return nil }
        return Backdrop(scene: scene, file: file, image: image)
    }

    // Resolve the cached choice synchronously. Preserve the cursor from before this
    // selection so the online refresh doesn't inadvertently advance a second time.
    func select(game: Int, account: mhyAccount) {
        guard catalog.indices.contains(game) else { return }
        let entry = catalog[game]
        let mode = account.preferences.home.mode
        let previous = selection?.mode == mode ? account.preferences.backgrounds[entry.id] : nil
        if selection?.game != game {
            info = nil
            banners = [:]
        }
        selection = Selection(game: game, previous: previous, mode: mode)
        let scenes = mhyScene.playlist(entry.cachedScenes(), mode: mode)
        available = scenes.filter { mhyPaths.contains(entry.backgroundDirectory.appendingPathComponent($0.name)) }
        background = mhyScene.rotation(available, after: previous).lazy.compactMap { self.cached($0, entry: entry) }.first
        if let background { account.preferences.backgrounds[entry.id] = background.scene.name }
    }

    func advance(account: mhyAccount) {
        guard let selection, available.count > 1 else { return }
        let entry = catalog[selection.game]
        let current = background?.scene.name
        for scene in mhyScene.rotation(available, after: current) where scene.name != current {
            guard let next = cached(scene, entry: entry) else {
                available.removeAll { $0 == scene }
                continue
            }
            background = next
            account.preferences.backgrounds[entry.id] = scene.name
            account.save()
            return
        }
    }

    func load(_ request: Selection, account: mhyAccount) async {
        guard request == selection, !Task.isCancelled else { return }
        let entry = catalog[request.game]
        async let art: Void = loadDisplays(request)
        await loadBackground(request, entry: entry, account: account)
        await art
        if selection == request, background == nil, !Task.isCancelled,
           let poster = entries[entry.id]?.display.background?.url, let fallback = mhyScene(poster: poster),
           let image = await Self.image(fallback.poster, in: entry.backgroundDirectory), Self.isBackdrop(image),
           selection == request, !Task.isCancelled {
            background = Backdrop(scene: fallback, file: entry.backgroundDirectory.appendingPathComponent(fallback.name), image: image)
        }
    }

    private func loadDisplays(_ request: Selection) async {
        let cache = mhyPaths.media.appendingPathComponent("game-displays.json")
        let remote = await Self.api("getGames")
        guard selection == request, !Task.isCancelled else { return }
        func decode(_ data: Data) -> GameList? {
            guard data.count <= 1_048_576, let list = try? JSONDecoder().decode(GameList.self, from: data),
                  !list.data.games.isEmpty else { return nil }
            return list
        }
        let list: GameList
        if let remote, let fresh = decode(remote) {
            list = fresh
            if mhyPaths.contains(cache, allowMissing: true) { try? remote.write(to: cache, options: .atomic) }
        } else if entries.isEmpty, mhyPaths.contains(cache),
                  let size = try? cache.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_048_576,
                  let data = try? Data(contentsOf: cache), let saved = decode(data) {
            list = saved
        } else { return }
        entries = Dictionary(list.data.games.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func display(for index: Int) -> Display? {
        guard catalog.indices.contains(index) else { return nil }
        return entries[catalog[index].id]?.display
    }

    var promotion: Resource? {
        guard let selection else { return nil }
        return entries[catalog[selection.game].id]?.promotion
    }

    private func loadBackground(_ request: Selection, entry: mhyVisual, account: mhyAccount) async {
        let initial = background?.scene
        let data = await Self.api("getAllGameBasicInfo")
        guard selection == request, !Task.isCancelled else { return }
        var scenes = data.map { mhyScene.list(in: $0, game: entry.id) } ?? []
        if scenes.isEmpty {
            scenes = entry.cachedScenes()
        } else if let data {
            entry.saveCatalog(data)
        }
        let playlist = mhyScene.playlist(scenes, mode: request.mode)
        guard !playlist.isEmpty else { return }
        // Publish the first poster immediately. Fetch the remaining posters (not videos)
        // so the next button only ever switches between local images.
        var ready: [mhyScene] = []
        for scene in mhyScene.rotation(playlist, after: request.previous) {
            guard selection == request, !Task.isCancelled else { return }
            let folder = entry.backgroundDirectory
            guard let image = await Self.image(scene.poster, in: folder), Self.isBackdrop(image) else { continue }
            guard selection == request, !Task.isCancelled else { return }
            if ready.isEmpty, background?.scene == initial || !playlist.contains(where: { $0 == background?.scene }) {
                if background?.scene != scene {
                    background = Backdrop(scene: scene, file: folder.appendingPathComponent(scene.name), image: image)
                }
                if account.preferences.backgrounds[entry.id] != scene.name {
                    account.preferences.backgrounds[entry.id] = scene.name
                    account.save()
                }
            }
            ready.append(scene)
            available = playlist.filter { ready.contains($0) || available.contains($0) }
        }
        if selection == request, !Task.isCancelled, !ready.isEmpty { available = ready }
    }

    struct NewsRequest: Equatable {
        let selection: Selection?
        let banners: Bool
        let notices: Bool
    }

    func loadNews(_ options: NewsRequest) async {
        guard options.banners || options.notices, let request = options.selection, request == selection else { return }
        let entry = catalog[request.game]
        guard let data = await Self.api("getGameContent", id: entry.id), selection == request,
              let result = try? JSONDecoder().decode(Content.self, from: data) else { return }
        let content = result.data.content
        let fallback = mhyGameInfo.all[request.game]
        // Publish the current notices even if a banner is slow or the official list is empty.
        info = mhyGameInfo(intro: fallback.intro, posts: content.posts, banners: info?.banners ?? fallback.banners)
        guard options.banners else { return }
        var slides: [mhyGameInfo.mhyBanner] = []
        var loaded: [String: NSImage] = [:]
        for slide in content.banners.prefix(20) {
            guard selection == request, !Task.isCancelled else { return }
            if let url = mhyMediaSource.image(slide.image.url), let image = await Self.image(url, in: entry.folder) {
                loaded[slide.id] = image
                slides.append(.init(name: slide.id, link: slide.image.link ?? ""))
            }
        }
        guard selection == request, !Task.isCancelled else { return }
        banners = loaded
        info = mhyGameInfo(intro: fallback.intro, posts: content.posts, banners: slides)
    }
}

// Drop the transparent padding around a wordmark so layout frames refer to the visible logo.
private let trimmedArtworkCache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.totalCostLimit = 16 * 1024 * 1024
    return cache
}()

private func mhyTrimmedLogo(_ image: NSImage, key: String) -> NSImage {
    if let cached = trimmedArtworkCache.object(forKey: key as NSString) { return cached }
    guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
    let width = source.width, height = source.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
    context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
    var minX = width, minY = height, maxX = -1, maxY = -1
    for y in 0..<height {
        for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 8 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    guard maxX >= minX, maxY >= minY,
          let cropped = source.cropping(to: CGRect(x: minX, y: minY,
                                                   width: maxX - minX + 1, height: maxY - minY + 1)) else { return image }
    let trimmed = NSImage(cgImage: cropped, size: NSSize(width: cropped.width, height: cropped.height))
    trimmedArtworkCache.setObject(trimmed, forKey: key as NSString, cost: cropped.width * cropped.height * 4)
    return trimmed
}

private func mhyTrimmedArtwork(_ name: String) -> NSImage? {
    if let cached = trimmedArtworkCache.object(forKey: name as NSString) { return cached }
    guard let url = Bundle.module.url(forResource: name, withExtension: "png"),
          let image = NSImage(contentsOf: url) else { return nil }
    return mhyTrimmedLogo(image, key: name)
}

// Hub artwork, sidebar icons and logos share the same per-game cache and bundled fallback.
struct mhyCatalogArt: View {
    let game: Int
    let source: String?
    let fallback: String
    var trimmed = false
    @State private var loaded: NSImage?

    private var displayed: NSImage? {
        if let loaded { return loaded }
        return trimmed ? mhyTrimmedArtwork(fallback + String(game)) : nil
    }

    var body: some View {
        (displayed.map { Image(nsImage: $0) } ?? mhyArtwork(fallback + String(game)))
            .resizable().interpolation(.high)
            .task(id: source) {
                loaded = nil
                guard let url = source.flatMap(mhyMediaSource.image), mhyVisual.catalog.indices.contains(game) else { return }
                let image = await mhyMedia.image(url, in: mhyVisual.catalog[game].folder)
                if !Task.isCancelled {
                    loaded = trimmed ? image.map { mhyTrimmedLogo($0, key: url.absoluteString) } : image
                }
            }
    }
}
