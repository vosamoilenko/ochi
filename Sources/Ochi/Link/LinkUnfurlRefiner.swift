import Darwin
import Foundation
import os

struct LinkPreview: Sendable, Equatable, Codable {
    var title: String?
    var siteName: String?
    var summary: String?
    var imageFilename: String?
    var iconFilename: String?

    static let empty = LinkPreview()
}

struct LinkUnfurlRefiner: ClipRefiner {
    static let stampKey = "link.unfurl"

    private static let iconMaxPixel = 64

    private let blobs: BlobStore?
    private let fetcher: LinkFetcher

    let enabledPreference = RefinerPreference.linkPreviews
    let claimedKinds: Set<ClipKind> = [.link]
    let producedKinds: Set<ClipKind> = []
    let detailSlot: ClipDetail.Slot? = .link
    let refreshCadence: RefreshCadence = .perItem
    let batchLimit = 32

    init(blobs: BlobStore?, fetcher: LinkFetcher = .shared) {
        self.blobs = blobs
        self.fetcher = fetcher
    }

    func refine(_ record: ClipRecord) async -> ClipPatch {
        guard let urlString = record.previewText, let url = URL(string: urlString) else {
            // Nothing to fetch. Stamped anyway, or the drain re-queries this row forever.
            return .stamped(record.id)
        }
        return ClipPatch(id: record.id, kind: nil, detail: .link(await preview(for: url)))
    }

    // MARK: - Private

    private func preview(for url: URL) async -> LinkPreview {
        guard let (html, finalURL) = await html(from: url) else { return .empty }
        let card = OpenGraphParser.card(from: html, baseURL: finalURL)
        guard !card.isEmpty else { return .empty }

        return LinkPreview(
            title: card.title,
            siteName: card.siteName,
            summary: card.summary,
            imageFilename: await storedImage(card.imageURL, maxPixel: BlobStore.thumbnailMaxPixel),
            iconFilename: await storedImage(card.iconURL, maxPixel: Self.iconMaxPixel)
        )
    }

    private func html(from url: URL) async -> (html: String, finalURL: URL)? {
        guard let (head, response) = await fetcher.get(url, as: .html) else { return nil }
        guard let html = String(data: head, encoding: .utf8)
            ?? String(data: head, encoding: .isoLatin1)
        else { return nil }
        return (html, response.url ?? url)
    }

    private func storedImage(_ url: URL?, maxPixel: Int) async -> String? {
        guard let url, let blobs else { return nil }
        guard let (data, _) = await fetcher.get(url, as: .image), !data.isEmpty else { return nil }
        // Servers often answer a missing favicon with an HTML error page and a 200; `Thumbnailer` returning nil catches it.
        guard let png = Thumbnailer.png(from: data, maxPixel: maxPixel) else { return nil }
        return try? await blobs.store(imageData: png, type: "public.png")
    }
}

/// Every URL, including each redirect hop, the `og:image` and the favicon, passes `permits` first,
/// so a copied link cannot become a request to the router, a cloud metadata endpoint or a tailnet host.
struct LinkFetcher: Sendable {
    enum Body: Sendable {
        case html, image

        var limit: Int {
            switch self {
            case .html: LinkFetcher.maxHTMLBytes
            case .image: LinkFetcher.maxImageBytes
            }
        }

        func accepts(contentType raw: String?) -> Bool {
            let type = raw?.lowercased() ?? ""
            guard !type.isEmpty else { return true }
            switch self {
            case .html: return type.contains("html") || type.contains("xml")
            case .image: return type.hasPrefix("image/") || type.contains("octet-stream")
            }
        }
    }

    static let maxHTMLBytes = 512 * 1024
    static let maxImageBytes = 8 * 1024 * 1024
    static let maxRedirects = 5
    private static let requestTimeout: TimeInterval = 10
    private static let resourceTimeout: TimeInterval = 15

    /// A default `URLSession` user agent gets a login wall or a 403 from many large sites.
    private static let userAgent = """
        Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 \
        (KHTML, like Gecko) Version/18.0 Safari/605.1.15
        """

    /// One session for the process: refiners are rebuilt on every settings change, and a session per refiner
    /// is never invalidated. Ephemeral, so no cookies or cache carry over between URLs.
    static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    static let shared = LinkFetcher(session: sharedSession, permits: LinkURLPolicy.permits)

    let session: URLSession
    let permits: @Sendable (URL) async -> Bool

    func get(_ url: URL, as body: Body) async -> (Data, HTTPURLResponse)? {
        guard await permits(url) else {
            NSLog("LinkUnfurlRefiner: not fetching \(url.host() ?? "that URL") — not a public http(s) host")
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,image/*;q=0.8", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false

        let collector = BoundedDataCollector(body: body, permits: permits)
        let task = session.dataTask(with: request)
        task.delegate = collector
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    collector.attach(continuation: continuation)
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
        } catch {
            NSLog("LinkUnfurlRefiner: \(url.host() ?? "request") failed — \(error.localizedDescription)")
            return nil
        }
    }
}

/// Streams response chunks directly through `URLSessionDataDelegate` instead of awaiting 1 byte at a time,
/// enforcing redirect SSRF checks, content-type validation, and strict byte caps with immediate cancellation.
private final class BoundedDataCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct State {
        var hops = 0
        var response: HTTPURLResponse?
        var data = Data()
        var finishedWithCap = false
        var rejected = false
        var continuation: CheckedContinuation<(Data, HTTPURLResponse)?, any Error>?
    }

    private let body: LinkFetcher.Body
    private let permits: @Sendable (URL) async -> Bool
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(body: LinkFetcher.Body, permits: @escaping @Sendable (URL) async -> Bool) {
        self.body = body
        self.permits = permits
    }

    func attach(continuation: CheckedContinuation<(Data, HTTPURLResponse)?, any Error>) {
        state.withLock { $0.continuation = continuation }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        let hop = state.withLock { s -> Int in
            s.hops += 1
            return s.hops
        }
        guard hop <= LinkFetcher.maxRedirects, let url = request.url, await permits(url) else {
            state.withLock { $0.rejected = true }
            return nil
        }
        return request
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              body.accepts(contentType: http.value(forHTTPHeaderField: "Content-Type")),
              !(body == .image && http.expectedContentLength > Int64(body.limit))
        else {
            state.withLock { $0.rejected = true }
            completionHandler(.cancel)
            return
        }
        state.withLock { s in
            s.response = http
            if http.expectedContentLength > 0 {
                s.data.reserveCapacity(min(Int(http.expectedContentLength), body.limit))
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        let shouldCancel = state.withLock { s -> Bool in
            guard !s.rejected, !s.finishedWithCap else { return true }
            let remaining = body.limit - s.data.count
            if chunk.count > remaining {
                if body == .image {
                    s.rejected = true
                    s.data.removeAll(keepingCapacity: false)
                    return true
                }
                if remaining > 0 {
                    s.data.append(chunk.prefix(remaining))
                }
                s.finishedWithCap = true
                return true
            }
            s.data.append(chunk)
            return false
        }
        if shouldCancel {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let outcome = state.withLock { s -> (
            continuation: CheckedContinuation<(Data, HTTPURLResponse)?, any Error>?,
            result: (Data, HTTPURLResponse)?,
            rejected: Bool,
            finishedWithCap: Bool
        ) in
            let cont = s.continuation
            s.continuation = nil
            let res: (Data, HTTPURLResponse)? = (!s.rejected && s.response != nil) ? (s.data, s.response!) : nil
            return (cont, res, s.rejected, s.finishedWithCap)
        }
        guard let continuation = outcome.continuation else { return }
        if outcome.finishedWithCap, let result = outcome.result {
            continuation.resume(returning: result)
        } else if outcome.rejected {
            continuation.resume(returning: nil)
        } else if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume(returning: outcome.result)
        }
    }
}

/// Resolved rather than matched on the host string: `2130706433`, `0x7f.1` or a DNS name can reach a private address.
/// The resolution is not pinned to the connection `URLSession` opens, so a DNS answer that changes in between is not covered.
enum LinkURLPolicy {
    static func permits(_ url: URL) async -> Bool {
        guard let host = host(of: url) else { return false }
        let addresses = await withCheckedContinuation { (done: CheckedContinuation<[[UInt8]], Never>) in
            DispatchQueue.global(qos: .utility).async { done.resume(returning: resolve(host)) }
        }
        return !addresses.isEmpty && addresses.allSatisfy(isPublic)
    }

    /// `localhost` names are refused: resolvers answer them locally whatever DNS says.
    static func host(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = url.host(percentEncoded: false)?.lowercased()
        else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host != "localhost", !host.hasSuffix(".localhost") else { return nil }
        return host
    }

    static func isPublic(_ address: [UInt8]) -> Bool {
        switch address.count {
        case 4: return isPublicIPv4(address)
        case 16: return isPublicIPv6(address)
        default: return false
        }
    }

    static func isPublic(literal: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, literal, &v4) == 1 { return isPublic(withUnsafeBytes(of: &v4) { Array($0) }) }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, literal, &v6) == 1 { return isPublic(withUnsafeBytes(of: &v6) { Array($0) }) }
        return false
    }

    private static func isPublicIPv4(_ a: [UInt8]) -> Bool {
        switch (a[0], a[1]) {
        case (0, _), (10, _), (127, _): return false
        case (169, 254): return false
        case (172, 16...31), (192, 168): return false
        case (100, 64...127): return false
        case (192, 0) where a[2] == 0, (198, 18...19): return false
        case (224..., _): return false
        default: return true
        }
    }

    private static func isPublicIPv6(_ a: [UInt8]) -> Bool {
        let head = a[0..<12]
        // IPv4-mapped (`::ffff:a.b.c.d`), IPv4-compatible (`::a.b.c.d`) and NAT64 (`64:ff9b::a.b.c.d`)
        // all carry an IPv4 address that is the real destination.
        if head.elementsEqual([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff])
            || head.allSatisfy({ $0 == 0 })
            || head.elementsEqual([0, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0]) {
            // `::` and `::1` land here too, as 0.0.0.0 and 0.0.0.1, which the IPv4 rule refuses.
            return isPublicIPv4(Array(a[12..<16]))
        }
        if a[0] == 0xfe, a[1] & 0xc0 == 0x80 { return false }
        if a[0] == 0xfe, a[1] & 0xc0 == 0xc0 { return false }
        if a[0] & 0xfe == 0xfc { return false }
        if a[0] == 0xff { return false }
        return true
    }

    private static func resolve(_ host: String) -> [[UInt8]] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(first) }
        return sequence(first: first, next: { $0.pointee.ai_next }).compactMap { info in
            guard let address = info.pointee.ai_addr else { return nil }
            switch info.pointee.ai_family {
            case AF_INET:
                return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    var raw = $0.pointee.sin_addr
                    return withUnsafeBytes(of: &raw) { Array($0) }
                }
            case AF_INET6:
                return address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    var raw = $0.pointee.sin6_addr
                    return withUnsafeBytes(of: &raw) { Array($0) }
                }
            default:
                return nil
            }
        }
    }
}
