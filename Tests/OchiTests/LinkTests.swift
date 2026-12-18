import Foundation
import Testing

@testable import Ochi

@Suite struct LinkParserTests {
    @Test func plainURLIsALink() {
        #expect(LinkParser.url(from: "https://example.com/a/b?c=1") == "https://example.com/a/b?c=1")
    }

    @Test func schemeAndHostAreNormalisedButThePathIsNot() {
        #expect(LinkParser.url(from: "HTTPS://Example.COM/Path") == "https://example.com/Path")
    }

    @Test func bareWWWHostIsPromoted() {
        #expect(LinkParser.url(from: "www.example.com") == "https://www.example.com")
    }

    @Test func textContainingAURLIsNotALink() {
        #expect(LinkParser.url(from: "see https://example.com for details") == nil)
        #expect(LinkParser.url(from: "https://example.com\nhttps://other.com") == nil)
    }

    @Test func nonWebSchemesAreNotLinks() {
        for raw in ["mailto:a@b.com", "file:///tmp/x", "ftp://example.com", "notchclipboard://x"] {
            #expect(LinkParser.url(from: raw) == nil, "\(raw) should not be a link")
        }
    }

    @Test func dottedTokensAreNotLinks() {
        for raw in ["Package.swift", "1.2.3", "example.com", "README.md"] {
            #expect(LinkParser.url(from: raw) == nil, "\(raw) should not be a link")
        }
    }

    @Test func hostWithoutADotIsNotALinkExceptLocalhost() {
        #expect(LinkParser.url(from: "http://router") == nil)
        #expect(LinkParser.url(from: "http://localhost:3000/api") == "http://localhost:3000/api")
    }

    @Test func absurdlyLongStringsAreNotLinks() {
        let long = "https://example.com/" + String(repeating: "a", count: 4000)
        #expect(LinkParser.url(from: long) == nil)
    }

    @Test func hostDropsWWWForTheCardLabel() {
        #expect(LinkParser.host(of: "https://www.example.com/x") == "example.com")
        #expect(LinkParser.host(of: "https://docs.example.com/x") == "docs.example.com")
    }

    @Test func classifierPrefersLinkOverText() {
        let snapshot = PasteboardSnapshot(
            types: ["public.url", "public.utf8-plain-text"],
            plainText: "https://example.com/post"
        )
        #expect(ClipClassifier.classify(snapshot)?.kind == .link)
    }

    @Test func linkAndTextHashDifferently() {
        let link = ClipPayload.link(url: "https://example.com")
        let text = ClipPayload.text("https://example.com")
        #expect(link.contentHash != text.contentHash)
    }
}

@Suite struct OpenGraphParserTests {
    private let base = URL(string: "https://example.com/blog/post")!

    @Test func readsTheOpenGraphCard() {
        let html = """
        <html><head>
        <meta property="og:title" content="A Post About Things">
        <meta property="og:site_name" content="Example">
        <meta property="og:description" content="Short summary.">
        <meta property="og:image" content="/img/hero.png">
        <link rel="icon" href="/favicon.png">
        </head><body>ignored</body></html>
        """
        let card = OpenGraphParser.card(from: html, baseURL: base)
        #expect(card.title == "A Post About Things")
        #expect(card.siteName == "Example")
        #expect(card.summary == "Short summary.")
        #expect(card.imageURL?.absoluteString == "https://example.com/img/hero.png")
        #expect(card.iconURL?.absoluteString == "https://example.com/favicon.png")
    }

    @Test func handlesReversedAttributeOrderAndSingleQuotes() {
        let html = "<meta content='Reversed' property='og:title'>"
        #expect(OpenGraphParser.card(from: html, baseURL: base).title == "Reversed")
    }

    @Test func fallsBackToTwitterTagsThenTheTitleElement() {
        let twitter = "<meta name=\"twitter:title\" content=\"From Twitter\">"
        #expect(OpenGraphParser.card(from: twitter, baseURL: base).title == "From Twitter")

        let titleOnly = "<html><head><title>Just A Title</title></head></html>"
        #expect(OpenGraphParser.card(from: titleOnly, baseURL: base).title == "Just A Title")
    }

    @Test func decodesEntitiesAndCollapsesWhitespace() {
        let html = """
        <meta property="og:title" content="Tom &amp; Jerry&#8212;the
        sequel">
        """
        #expect(OpenGraphParser.card(from: html, baseURL: base).title == "Tom & Jerry—the sequel")
    }

    @Test func resolvesProtocolRelativeImages() {
        let html = "<meta property=\"og:image\" content=\"//cdn.example.com/a.png\">"
        let card = OpenGraphParser.card(from: html, baseURL: base)
        #expect(card.imageURL?.absoluteString == "https://cdn.example.com/a.png")
    }

    @Test func rejectsNonHTTPImages() {
        let html = "<meta property=\"og:image\" content=\"data:image/png;base64,AAAA\">"
        #expect(OpenGraphParser.card(from: html, baseURL: base).imageURL == nil)
    }

    @Test func discardsHandlesAsSiteNames() {
        let html = "<meta name=\"twitter:site\" content=\"@example\">"
        #expect(OpenGraphParser.card(from: html, baseURL: base).siteName == nil)
    }

    @Test func guessesFaviconWhenThePageDeclaresNone() {
        let card = OpenGraphParser.card(from: "<html><head></head></html>", baseURL: base)
        #expect(card.iconURL?.absoluteString == "https://example.com/favicon.ico")
    }

    @Test func capsFieldLength() {
        let long = String(repeating: "x", count: 900)
        let html = "<meta property=\"og:description\" content=\"\(long)\">"
        let summary = OpenGraphParser.card(from: html, baseURL: base).summary ?? ""
        #expect(summary.count <= OpenGraphParser.maxFieldLength + 1)
    }
}

@Suite struct LinkClipDisplayTests {
    private func clip(
        url: String = "https://www.example.com/blog/a-post?ref=x",
        title: String? = nil,
        siteName: String? = nil,
        image: String? = nil
    ) -> Clip {
        Clip(
            id: UUID(),
            kind: .link,
            createdAt: Date(),
            isFavorite: false,
            sourceBundleID: "com.apple.Safari",
            text: url,
            linkTitle: title,
            linkSiteName: siteName,
            linkImageFilename: image
        )
    }

    @Test func bareCardFallsBackToHostAndPath() {
        let bare = clip()
        #expect(bare.linkSource == "example.com")
        #expect(bare.linkHeadline == "/blog/a-post?ref=x")
        #expect(bare.hasLinkPreview == false)
    }

    @Test func unfurledCardPrefersTheSiteAndTitle() {
        let unfurled = clip(title: "A Post", siteName: "Example Blog", image: "a.png")
        #expect(unfurled.linkSource == "Example Blog")
        #expect(unfurled.linkHeadline == "A Post")
        #expect(unfurled.hasLinkPreview)
    }

    @Test func rootURLFallsBackToTheHost() {
        #expect(clip(url: "https://example.com").linkHeadline == "example.com")
        #expect(clip(url: "https://example.com/").linkHeadline == "example.com")
    }

    @Test func searchMatchesTitleSiteAndURL() {
        let unfurled = clip(title: "Swift Concurrency", siteName: "Example Blog")
        #expect(unfurled.matchesSearch("concurrency"))
        #expect(unfurled.matchesSearch("example blog"))
        #expect(unfurled.matchesSearch("a-post"))
        #expect(!unfurled.matchesSearch("kotlin"))
    }

    @Test func onlyAnUnattemptedLinkIsPending() {
        var fresh = clip()
        #expect(fresh.isLinkPreviewPending)

        fresh.linkFetchAttempted = true
        #expect(!fresh.isLinkPreviewPending)

        let unfurled = clip(title: "A Post", image: "a.png")
        #expect(!unfurled.isLinkPreviewPending)
    }

    @Test func otherKindsAreNeverPending() {
        let text = Clip(
            id: UUID(),
            kind: .text,
            createdAt: Date(),
            isFavorite: false,
            sourceBundleID: "x",
            text: "hello"
        )
        #expect(!text.isLinkPreviewPending)
    }

    @Test func linksFilterMatchesOnlyLinks() {
        #expect(ClipFilter.links.matches(clip()))
        #expect(!ClipFilter.links.matches(
            Clip(
                id: UUID(),
                kind: .text,
                createdAt: Date(),
                isFavorite: false,
                sourceBundleID: "x",
                text: "hello"
            )
        ))
    }
}

@Suite struct OpenGraphAttributeTests {
    private let base = URL(string: "https://example.com/post")!

    @Test func aPrefixedAttributeIsNotReadAsTheRealOne() {
        let html = #"<meta property="og:title" data-content="Wrong" content="Right">"#
        #expect(OpenGraphParser.card(from: html, baseURL: base).title == "Right")
        let only = #"<meta property="og:title" data-content="Wrong">"#
        #expect(OpenGraphParser.card(from: only, baseURL: base).title == nil)
    }
}

@Suite struct LinkURLPolicyTests {
    @Test func privateAndSpecialAddressesAreRefused() {
        for literal in [
            "127.0.0.1", "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.1.1", "169.254.169.254",
            "0.0.0.0", "100.100.100.100", "224.0.0.1", "255.255.255.255",
            "::1", "::", "fe80::1", "fc00::1", "fd12:3456::1", "ff02::1", "::ffff:127.0.0.1",
            "::ffff:10.0.0.1", "64:ff9b::a00:1"
        ] {
            #expect(!LinkURLPolicy.isPublic(literal: literal), "\(literal)")
        }
    }

    @Test func publicAddressesAreAllowed() {
        for literal in ["93.184.216.34", "172.32.0.1", "8.8.8.8", "2606:4700::1111", "::ffff:8.8.8.8"] {
            #expect(LinkURLPolicy.isPublic(literal: literal), "\(literal)")
        }
    }

    @Test func onlyHTTPAndNotLocalhost() {
        #expect(LinkURLPolicy.host(of: URL(string: "https://example.com/")!) == "example.com")
        #expect(LinkURLPolicy.host(of: URL(string: "http://[::1]:8080/")!) == "::1")
        for raw in ["file:///etc/passwd", "ftp://example.com/", "http://localhost:3000/",
                    "http://LOCALHOST./", "http://app.localhost/", "data:text/html,hi"] {
            #expect(LinkURLPolicy.host(of: URL(string: raw)!) == nil, "\(raw)")
        }
    }

    @Test func disguisedLoopbackIsRefused() async {
        for raw in ["http://127.0.0.1/", "http://2130706433/", "http://0x7f.1/", "http://[::1]/",
                    "http://10.0.0.1/", "http://169.254.169.254/latest/meta-data/"] {
            #expect(await !LinkURLPolicy.permits(URL(string: raw)!), "\(raw)")
        }
    }
}

/// Serves canned responses for `stub.test`, so the fetcher's limits run against a real `URLSession`
/// without the network.
final class LinkStubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let client else { return }
        func respond(_ status: Int, _ headers: [String: String], _ body: Data) {
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client.urlProtocol(self, didLoad: body)
            client.urlProtocolDidFinishLoading(self)
        }
        switch url.path() {
        case "/big.html":
            respond(200, ["Content-Type": "text/html"], Data(repeating: 0x61, count: 2 * LinkFetcher.maxHTMLBytes))
        case "/huge.png":
            respond(200, ["Content-Type": "image/png"], Data(repeating: 0, count: LinkFetcher.maxImageBytes + 1))
        case "/small.png":
            respond(200, ["Content-Type": "image/png"], Data(repeating: 0, count: 1024))
        case "/page.pdf":
            respond(200, ["Content-Type": "application/pdf"], Data("%PDF".utf8))
        case "/secret":
            respond(200, ["Content-Type": "text/html"], Data("<title>internal</title>".utf8))
        case "/to-private":
            redirect(to: "http://10.0.0.1/secret")
        default:
            if url.path().hasPrefix("/hop/"), let hop = Int(url.lastPathComponent) {
                redirect(to: hop >= 10 ? "http://stub.test/small.png" : "http://stub.test/hop/\(hop + 1)")
            } else {
                respond(404, [:], Data())
            }
        }
    }

    private func redirect(to target: String) {
        let destination = URL(string: target)!
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target]
        )!
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite struct LinkFetcherTests {
    private let fetcher: LinkFetcher = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LinkStubProtocol.self]
        return LinkFetcher(session: URLSession(configuration: configuration)) { url in
            guard let host = LinkURLPolicy.host(of: url) else { return false }
            return host == "stub.test" || LinkURLPolicy.isPublic(literal: host)
        }
    }()

    @Test func aPageIsReadOnlyAsFarAsTheCap() async throws {
        let (data, _) = try #require(await fetcher.get(URL(string: "http://stub.test/big.html")!, as: .html))
        #expect(data.count == LinkFetcher.maxHTMLBytes)
    }

    @Test func anImageOverTheCapIsDropped() async {
        #expect(await fetcher.get(URL(string: "http://stub.test/huge.png")!, as: .image) == nil)
        #expect(await fetcher.get(URL(string: "http://stub.test/small.png")!, as: .image)?.0.count == 1024)
    }

    @Test func aContentTypeTheBodyDoesNotWantIsNotRead() async {
        #expect(await fetcher.get(URL(string: "http://stub.test/page.pdf")!, as: .html) == nil)
        #expect(await fetcher.get(URL(string: "http://stub.test/big.html")!, as: .image) == nil)
    }

    @Test func aRefusedURLIsNeverRequested() async {
        #expect(await fetcher.get(URL(string: "http://10.0.0.1/")!, as: .html) == nil)
        #expect(await fetcher.get(URL(string: "file:///etc/hosts")!, as: .html) == nil)
    }

    @Test func redirectsAreHeldToTheSameRule() async {
        #expect(await fetcher.get(URL(string: "http://stub.test/to-private")!, as: .html) == nil)
        #expect(await fetcher.get(URL(string: "http://stub.test/hop/1")!, as: .image) == nil)
        #expect(await fetcher.get(URL(string: "http://stub.test/hop/7")!, as: .image)?.0.count == 1024)
    }
}
