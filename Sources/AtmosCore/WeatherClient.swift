import Foundation
import Network

struct WeatherResponse: Sendable {
    struct Observation: Sendable {
        let weather: CurrentWeather
        let receivedAt: Date
    }

    var observation: Observation?
    var forecast: JMAForecast?
}

protocol WeatherFetching: Sendable {
    func fetch(waitForConnectivity: Bool) async -> WeatherResponse
}

struct WeatherClient: WeatherFetching {
    private static let openMeteo = URL(
        string: "https://api.open-meteo.com/v1/forecast?latitude=35.7&longitude=139.8&current=weather_code")!
    private static let jma = URL(string: "https://www.jma.go.jp/bosai/jmatile/data/wdist/VPFD/130010.json")!
    private static let maximumResponseSize = 1_000_000

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }
    }

    private enum Reply: Sendable {
        case openMeteo(OpenMeteoResponse?, Date)
        case jma(JMAForecast?)
        case deadline
    }

    func fetch(waitForConnectivity: Bool) async -> WeatherResponse {
        if waitForConnectivity, !(await waitForNetwork()) { return WeatherResponse() }

        let deadline = ContinuousClock.now + .seconds(10)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForResource = 10
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        return await withTaskGroup(of: Reply.self) { group in
            group.addTask {
                let response: OpenMeteoResponse? = await get(Self.openMeteo, session: session)
                return ContinuousClock.now < deadline ? .openMeteo(response, .now) : .deadline
            }
            group.addTask {
                let forecast: JMAForecast? = await get(Self.jma, session: session)
                return ContinuousClock.now < deadline ? .jma(forecast) : .deadline
            }
            group.addTask {
                try? await Task.sleep(until: deadline, clock: .continuous)
                return .deadline
            }
            defer { group.cancelAll() }

            var result = WeatherResponse()
            for _ in 0..<2 {
                switch await group.next() {
                case .openMeteo(let response, let receivedAt):
                    if let response, let weather = CurrentWeather(code: response.current.weatherCode) {
                        result.observation = .init(weather: weather, receivedAt: receivedAt)
                    }
                case .jma(let forecast):
                    result.forecast = forecast
                case .deadline, nil:
                    return result
                }
            }
            return result
        }
    }

    func get<T: Decodable>(_ url: URL, session: URLSession) async -> T? {
        guard let (bytes, response) = try? await session.bytes(from: url, delegate: NoRedirects()) else { return nil }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            bytes.task.cancel()
            return nil
        }

        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < Self.maximumResponseSize else {
                    bytes.task.cancel()
                    return nil
                }
                data.append(byte)
            }
        } catch {
            bytes.task.cancel()
            return nil
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    // 先に共通の接続待ちを行い、接続できたら両方に同じ応答期限を使う。
    private func waitForNetwork() async -> Bool {
        let deadline = ContinuousClock.now + .seconds(120)
        let monitor = NWPathMonitor()
        let (paths, continuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        monitor.pathUpdateHandler = { continuation.yield($0.status == .satisfied) }
        monitor.start(queue: .global())
        defer {
            monitor.cancel()
            continuation.finish()
        }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await connected in paths where connected { return ContinuousClock.now < deadline }
                return false
            }
            group.addTask {
                try? await Task.sleep(until: deadline, clock: .continuous)
                return false
            }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
    }
}
