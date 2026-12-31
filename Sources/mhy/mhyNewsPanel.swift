import SwiftUI

private struct mhyTimer: Equatable {
    let count: Int
    let page: Int
    let interval: Double
    let paused: Bool
}

struct mhyNewsPanel: View {
    let info: mhyGameInfo
    let game: Int
    let interval: Double
    let settings: mhyHomeSettings
    let images: [String: NSImage]
    let animated: Bool
    var promotion: mhyMedia.Resource? = nil
    @State private var preview: NSImage?

    var previewURL: URL? {
        guard settings.showBanners, info.banners.isEmpty, let promotion else { return nil }
        return mhyMediaSource.image(promotion.url)
    }

    private var slideAnimation: Animation? { animated ? .easeInOut(duration: 0.35) : nil }
    @State private var page = 0
    @State private var category = "最新"
    @State private var paused = false
    let filters = ["最新":"","资讯":"POST_TYPE_INFO","公告":"POST_TYPE_ANNOUNCE","活动":"POST_TYPE_ACTIVITY"]

    var posts: [mhyGameInfo.mhyPost] {
        info.posts.filter { category == "最新" || $0.type == filters[category] }
    }

    var body: some View {
        VStack(spacing: 10) {
            if settings.showBanners, !info.banners.isEmpty {
                carousel
                    .onHover { paused = $0 }
                    .onDisappear { paused = false }
                    .task(id: mhyTimer(count: info.banners.count, page: page, interval: interval, paused: paused)) {
                        guard !paused, info.banners.count > 1 else { return }
                        do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                        guard !Task.isCancelled else { return }
                        withAnimation(slideAnimation) { page = (page + 1) % info.banners.count }
                    }
            } else if previewURL != nil, let preview {
                let card = Image(nsImage: preview).resizable().scaledToFit().frame(width: 360)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(mhyTheme.separator) }
                if let link = promotion?.link, let destination = URL(string: link), destination.scheme == "https" {
                    Link(destination: destination) { card }
                        .accessibilityLabel("打开\(games[game])宣传页面")
                } else {
                    card.accessibilityLabel("\(games[game])宣传图")
                }
            }
            if settings.showNotices, !info.posts.isEmpty { notices }
        }
        .tint(.white)
        .task(id: previewURL) {
            preview = nil
            guard let url = previewURL, mhyVisual.catalog.indices.contains(game) else { return }
            let image = await mhyMedia.image(url, in: mhyVisual.catalog[game].folder)
            if !Task.isCancelled { preview = image }
        }
    }

    private var carousel: some View {
        let current = page % info.banners.count
        let banner = info.banners[current]
        let name = banner.name
        return Button {
            if let target = URL(string: banner.link), target.scheme == "https" {
                NSWorkspace.shared.open(target)
            }
        } label: {
            (images[name].map { Image(nsImage: $0) } ?? mhyArtwork(name))
                .resizable().scaledToFill().frame(width: 360, height: 156).clipped()
                .id(name).transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                                  removal: .move(edge: .leading).combined(with: .opacity)))
        }
        .clipped()
        .accessibilityLabel("\(games[game])资讯轮播")
        .overlay(alignment: .bottomTrailing) {
            if info.banners.count > 1 {
                HStack(spacing: 0) {
                    ForEach(info.banners.indices, id: \.self) { index in
                        Button { withAnimation(slideAnimation) { page = index } } label: {
                            Capsule().fill(index == current ? mhyTheme.gold : Color.white.opacity(0.82))
                                .frame(width: index == current ? 18 : 6, height: 6)
                                .padding(.horizontal, 4).frame(height: 22).contentShape(Rectangle())
                        }.accessibilityLabel("第 \(index + 1) 张")
                    }
                }.padding(.horizontal, 4).background(.black.opacity(0.34), in: Capsule()).padding(10)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(mhyTheme.separator) }
    }

    private var notices: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 24) {
                ForEach(["最新","资讯","公告","活动"], id: \.self) { tab in
                    Button(tab) { withAnimation(slideAnimation) { category = tab } }
                        .foregroundStyle(category == tab ? mhyTheme.gold : .white)
                        .overlay(alignment: .bottom) {
                            if category == tab {
                                Capsule().fill(mhyTheme.gold).frame(height: 2).offset(y: 10)
                            }
                        }
                }
            }.font(.system(size: 15, weight: .semibold))
            mhyTheme.separator.frame(height: 1)
            if posts.isEmpty {
                Text("暂无相关内容").foregroundColor(.secondary)
            }
            ForEach(posts.prefix(max(1, min(4, settings.noticeCount)))) { post in
                if let target = URL(string: post.link), target.scheme == "https" {
                    Link(destination: target) {
                        HStack {
                            Text(post.title).lineLimit(1)
                            Spacer()
                            Text(post.date).foregroundColor(.white.opacity(0.7))
                        }
                    }
                }
            }
        }
        .font(.system(size: 14)).padding(16).frame(width: 360, alignment: .topLeading)
        .background(mhyTheme.ink.opacity(0.82))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(mhyTheme.separator) }
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
    }
}
