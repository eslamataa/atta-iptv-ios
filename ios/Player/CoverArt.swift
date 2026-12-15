import Foundation
import ImageIO
import SwiftUI
import UIKit

// Small, ephemeral thumbnails only. Requests have no cookies, credentials, disk
// cache or redirects. No image ever travels through the license service.
enum FetchCover {
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.httpMaximumConnectionsPerHost = 3
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 12
        return URLSession(configuration:cfg,delegate:DirectRequest(),delegateQueue:nil)
    }()
    static func decode(_ data: Data,hero: Bool = false) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData,nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...8192).contains(width),
              let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...8192).contains(height),
              width * height <= 20_000_000 else { return nil }
        let options:[CFString:Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:hero ? 1200:360,
            kCGImageSourceShouldCacheImmediately:true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary)
    }
    static func image(_ url: URL,hero: Bool = false) async throws -> CGImage? {
        guard Playlist.secureURL(url.absoluteString) == url else { return nil }
        let max = 1536 * 1024
        let (bytes,response) = try await session.bytes(from:url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.expectedContentLength <= Int64(max),
              ["image/jpeg","image/png","image/webp","image/heic","image/avif"].contains(http.mimeType?.lowercased() ?? "") else { return nil }
        var data = Data()
        data.reserveCapacity(65536)
        for try await byte in bytes {
            if data.count >= max || Task.isCancelled { return nil }
            data.append(byte)
        }
        try Task.checkCancellation()
        return decode(data,hero:hero)
    }
}

@MainActor
struct CoverArt: View {
    let url: URL?
    var wide: Bool = false
    var hero: Bool = false
    @State private var image: UIImage?
    private static let cache: NSCache<NSURL,UIImage> = {
        let value = NSCache<NSURL,UIImage>()
        value.countLimit = 96
        value.totalCostLimit = 18*1024*1024
        return value
    }()
    private static let backgroundCache: NSCache<NSURL,UIImage> = {
        let cache = NSCache<NSURL,UIImage>()
        cache.countLimit = 3
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()
    static func clearCache() { cache.removeAllObjects(); backgroundCache.removeAllObjects() }
    private var artwork: some View {
        Color.blue.opacity(0.14).overlay {
            if let image {
                Image(uiImage:image).resizable().aspectRatio(contentMode:hero ? .fill:.fit)
            } else if !hero {
                Image(systemName:"play.fill").flipsForRightToLeftLayoutDirection(false).foregroundStyle(Color.ice)
                    .font(wide ? .largeTitle:.body)
            }
        }.clipped()
    }
    var body: some View {
        Group {
            if hero { artwork }
            else if wide { artwork.aspectRatio(16.0/9.0,contentMode:.fit) }
            else { artwork.frame(width:url == nil ? 48:96,height:url == nil ? 48:54) }
        }
        .clipShape(.rect(cornerRadius:hero ? 20:12))
        .accessibilityHidden(true)
        .task(id:url) {
            image = nil
            guard let url else { return }
            let selected = hero ? Self.backgroundCache:Self.cache
            if let existing = selected.object(forKey:url as NSURL) { image = existing; return }
            guard let result = try? await FetchCover.image(url,hero:hero), !Task.isCancelled else { return }
            let loaded = UIImage(cgImage:result)
            selected.setObject(loaded,forKey:url as NSURL,cost:result.bytesPerRow*result.height)
            image = loaded
        }
    }
}
