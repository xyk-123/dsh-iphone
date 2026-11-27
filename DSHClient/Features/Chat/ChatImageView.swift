import SwiftUI

/// 消息里的图片：进入视野时按需加载（内存→磁盘→网络），点击可全屏。
struct ChatImageView: View {
    let attachmentId: String
    @ObservedObject var loader: AttachmentLoader
    var maxHeight: CGFloat = 220

    @State private var showFullscreen = false

    var body: some View {
        Group {
            if let data = loader.data(for: attachmentId), let image = UIImage(data: data) {
                Button {
                    showFullscreen = true
                } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: maxHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(5)
                                .background(.black.opacity(0.35), in: Circle())
                                .padding(6)
                        }
                }
                .buttonStyle(.plain)
                .fullScreenCover(isPresented: $showFullscreen) {
                    FullscreenImageView(
                        title: "聊天图片",
                        linkText: nil,
                        image: image
                    )
                }
            } else if let failure = loader.failure(for: attachmentId) {
                Button {
                    Task { await loader.load(attachmentId) }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "photo.badge.exclamationmark").font(.title3)
                        Text("加载失败，点重试").font(.caption2)
                        Text(failure).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(width: 170, height: 104)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.secondary.opacity(0.08))
                    ProgressView().controlSize(.small)
                }
                .frame(width: 150, height: 104)
                .task { await loader.load(attachmentId) }
            }
        }
    }
}

/// 服务器文件图片（`/api/file?path=...`），点击可全屏并复制 HTTPS 链接。
struct ServerFileImageView: View {
    let path: String
    @ObservedObject var loader: ServerFileLoader
    var maxHeight: CGFloat = 220
    var linkURL: URL?

    @State private var showFullscreen = false

    var body: some View {
        Group {
            if let data = loader.cached(path), let image = UIImage(data: data) {
                Button {
                    showFullscreen = true
                } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: maxHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .fullScreenCover(isPresented: $showFullscreen) {
                    FullscreenImageView(
                        title: (path as NSString).lastPathComponent,
                        linkText: linkURL?.absoluteString,
                        image: image
                    )
                }
            } else if let failure = loader.failure(for: path) {
                Button {
                    Task { await loader.load(path) }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "photo.badge.exclamationmark").font(.title3)
                        Text("加载失败，点重试").font(.caption2)
                        Text(failure).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(width: 180, height: 104)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.secondary.opacity(0.08))
                    ProgressView().controlSize(.small)
                }
                .frame(width: 150, height: 104)
                .task { await loader.load(path) }
            }
        }
    }
}

/// 全屏图片查看：双指缩放 + 拖动 + 复制链接。
struct FullscreenImageView: View {
    let title: String
    /// 服务器文件会带一个可复制的 HTTPS 链接
    let linkText: String?
    let image: UIImage

    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                scale = min(max(lastScale * value, 1), 6)
                            }
                            .onEnded { _ in
                                lastScale = scale
                                if scale <= 1.01 {
                                    withAnimation(.easeOut(duration: 0.2)) {
                                        scale = 1; lastScale = 1
                                        offset = .zero; lastOffset = .zero
                                    }
                                }
                            }
                    )
                    .simultaneousGesture(
                        DragGesture()
                            .onChanged { value in
                                guard scale > 1 else { return }
                                offset = CGSize(
                                    width: lastOffset.width + value.translation.width,
                                    height: lastOffset.height + value.translation.height
                                )
                            }
                            .onEnded { _ in lastOffset = offset }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            if scale > 1 {
                                scale = 1; lastScale = 1; offset = .zero; lastOffset = .zero
                            } else {
                                scale = 2.5; lastScale = 2.5
                            }
                        }
                    }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if let linkText {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            UIPasteboard.general.string = linkText
                            copied = true
                        } label: {
                            Label(copied ? "已复制" : "复制链接",
                                  systemImage: copied ? "checkmark" : "link")
                        }
                    }
                    ToolbarItem(placement: .bottomBar) {
                        Text(linkText)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
            }
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }
}

/// 待发送的本地图片
struct PendingImage: Identifiable, Equatable {
    let id = UUID()
    let data: Data
    let thumbnail: UIImage?

    static func == (lhs: PendingImage, rhs: PendingImage) -> Bool { lhs.id == rhs.id }

    init(data: Data) {
        self.data = data
        self.thumbnail = UIImage(data: data)
    }
}

/// 从相册选图并压缩到适合上传的尺寸。
enum ImageCompressor {
    static let maxDimension: CGFloat = 1600
    static let quality: CGFloat = 0.72

    static func compress(_ image: UIImage) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let longest = max(size.width, size.height)
        let scale = longest > maxDimension ? maxDimension / longest : 1
        let target = CGSize(width: size.width * scale, height: size.height * scale)

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: quality)
    }
}
