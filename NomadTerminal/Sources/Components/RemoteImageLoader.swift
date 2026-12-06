import SwiftUI
import ImageIO
import UIKit

/// Loads remote photos for cards: memory + disk cache, a retry, and downsampling
/// so a 2 MB / 4000 px upload doesn't cost a full decode per card.
///
/// Replaces `AsyncImage` for covers: it caches nothing, and inside lazy grids a
/// scroll cancels its load and leaves the card stuck on `.failure` — blank
/// covers in the feed and search.
actor RemoteImageLoader {
    static let shared = RemoteImageLoader()

    private let memory = NSCache<NSURL, UIImage>()
    private var inFlight: [URL: Task<UIImage, Error>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 32 << 20, diskCapacity: 300 << 20, diskPath: "remote-images")
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    init() { memory.countLimit = 200 }

    func image(for url: URL, maxPixel: CGFloat = 1400) async throws -> UIImage {
        if let hit = memory.object(forKey: url as NSURL) { return hit }
        if let task = inFlight[url] { return try await task.value }
        let task = Task<UIImage, Error> {
            var lastError: Error = URLError(.unknown)
            for attempt in 0..<3 {
                do {
                    let (data, response) = try await session.data(from: url)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        throw URLError(.badServerResponse)
                    }
                    guard let image = Self.downsample(data, maxPixel: maxPixel) else { throw URLError(.cannotDecodeContentData) }
                    return image
                } catch {
                    lastError = error
                    if attempt < 2 { try await Task.sleep(nanoseconds: UInt64(400_000_000 * (attempt + 1))) }
                }
            }
            throw lastError
        }
        inFlight[url] = task
        defer { inFlight[url] = nil }
        let image = try await task.value
        memory.setObject(image, forKey: url as NSURL)
        return image
    }

    private static func downsample(_ data: Data, maxPixel: CGFloat) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        let thumb = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                     kCGImageSourceCreateThumbnailWithTransform: true,
                     kCGImageSourceShouldCacheImmediately: true,
                     kCGImageSourceThumbnailMaxPixelSize: maxPixel] as CFDictionary
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumb) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// A cover photo that survives scrolling: shows the cached image instantly,
/// loads (with retries) otherwise, and falls back to `placeholder` only when
/// the photo really can't be fetched.
struct RemoteImage<Placeholder: View>: View {
    let url: URL
    @ViewBuilder var placeholder: (_ loading: Bool) -> Placeholder

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                placeholder(!failed)
            }
        }
        .task(id: url) {
            failed = false
            do {
                let loaded = try await RemoteImageLoader.shared.image(for: url)
                withAnimation(.easeOut(duration: 0.2)) { image = loaded }
            } catch is CancellationError {
                // Scrolled away — `.task` restarts it when the card comes back.
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
