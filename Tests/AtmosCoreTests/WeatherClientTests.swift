import Foundation
import Synchronization
import Testing

@testable import AtmosCore

struct WeatherClientTests {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WeatherURLProtocol.self]
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration)
    }()

    private func get(_ path: String) async -> OpenMeteoResponse? {
        await WeatherClient().get(URL(string: "https://weather.invalid/\(path)")!, session: session)
    }

    @Test(arguments: [(1_000_000, 0 as Int?), (1_000_001, nil)])
    func 応答が上限ちょうどなら読み一バイト超えたら失敗する(size: Int, expectedCode: Int?) async {
        defer { session.invalidateAndCancel() }
        let response = await get(String(size))
        #expect(response?.current.weatherCode == expectedCode)
    }

    @Test(.timeLimit(.minutes(1)))
    func 終わりのない応答は上限で通信を取り消す() async throws {
        defer { session.invalidateAndCancel() }
        WeatherURLProtocol.streamStopped.withLock { $0 = false }
        let deadline = ContinuousClock.now + .seconds(5)
        let response = await get("stream")
        #expect(response == nil)
        #expect(ContinuousClock.now < deadline)
        while !WeatherURLProtocol.streamStopped.withLock({ $0 }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(WeatherURLProtocol.streamStopped.withLock { $0 })
    }

    @Test func リダイレクトは失敗し転送先に要求を送らない() async {
        defer { session.invalidateAndCancel() }
        WeatherURLProtocol.redirectPaths.withLock { $0.removeAll() }
        let deadline = ContinuousClock.now + .seconds(5)
        let response = await get("redirect")
        #expect(response == nil)
        #expect(ContinuousClock.now < deadline)
        #expect(WeatherURLProtocol.redirectPaths.withLock { $0 } == ["/redirect"])
    }
}

private final class WeatherURLProtocol: URLProtocol, @unchecked Sendable {
    static let streamStopped = Mutex(false)
    static let redirectPaths = Mutex<[String]>([])
    private static let json = Data(#"{"current":{"weather_code":0}}"#.utf8)
    private static let spaces = Data(repeating: 0x20, count: 32_768)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        if url.path == "/redirect" || url.path == "/target" {
            Self.redirectPaths.withLock { $0.append(url.path) }
        }
        if url.path == "/redirect" {
            let target = URL(string: "https://target.invalid/target")!
            let response = HTTPURLResponse(
                url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.json)
        if url.path == "/stream" {
            sendSpaces()
            return
        }

        let size = Int(url.lastPathComponent) ?? Self.json.count
        client?.urlProtocol(self, didLoad: Data(repeating: 0x20, count: size - Self.json.count))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        if request.url?.path == "/stream" {
            Self.streamStopped.withLock { $0 = true }
        }
    }

    private func sendSpaces() {
        guard !Self.streamStopped.withLock({ $0 }) else { return }
        client?.urlProtocol(self, didLoad: Self.spaces)
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(5)) { [weak self] in
            self?.sendSpaces()
        }
    }
}
