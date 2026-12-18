import Foundation
import Testing
@testable import Tally

/// URLProtocol stub that holds the response until the test releases it.
final class GatedRatesProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var started = false
    nonisolated(unsafe) static var requestCount = 0
    static let gate = DispatchSemaphore(value: 0)
    static let payload = """
    {"result":"success","base_code":"USD","time_last_update_utc":"Thu, 10 Dec 2026 00:02:31 +0000",
     "rates":{"USD":1,"EUR":0.92,"RUB":88.5,"GBP":0.79,"UZS":12000,"MXN":20}}
    """.data(using: .utf8)!

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestCount += 1
        Self.started = true
        DispatchQueue.global().async {
            Self.gate.wait()
            let response = HTTPURLResponse(url: self.request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Self.payload)
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

@Suite("Rates service", .serialized)
@MainActor
struct RatesServiceTests {
    @Test("Turning updates off during a request keeps rates and cache untouched")
    func killSwitchDuringRequest() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GatedRatesProtocol.self]
        GatedRatesProtocol.started = false
        GatedRatesProtocol.requestCount = 0

        // Set via defaults: assigning the property would start a refresh of its own.
        UserDefaults.standard.set(true, forKey: "Tally.autoUpdateRates")
        let service = RatesService(baseDirectory: dir, session: URLSession(configuration: config))
        let fetch = Task { await service.fetchRatesNow() }
        while !GatedRatesProtocol.started { try await Task.sleep(for: .milliseconds(5)) }

        service.autoUpdateEnabled = false
        GatedRatesProtocol.gate.signal()
        await fetch.value

        #expect(GatedRatesProtocol.requestCount == 1)
        #expect(!service.hasRates)
        #expect(service.lastFetchedAt == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("rates-cache.json").path))
        #expect(service.statusMessage == "Обновление курсов отключено")
        UserDefaults.standard.removeObject(forKey: "Tally.autoUpdateRates")
    }

    @Test("A request that is not interrupted still saves rates")
    func normalFetchSaves() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GatedRatesProtocol.self]

        // Set via defaults: assigning the property would start a refresh of its own.
        UserDefaults.standard.set(true, forKey: "Tally.autoUpdateRates")
        let service = RatesService(baseDirectory: dir, session: URLSession(configuration: config))
        GatedRatesProtocol.gate.signal()
        await service.fetchRatesNow()

        #expect(service.hasRates)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("rates-cache.json").path))
        UserDefaults.standard.removeObject(forKey: "Tally.autoUpdateRates")
    }

    @Test("Automatic refresh: daily, with back-off after a failure, future dates are stale")
    func refreshSchedule() {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let hour: TimeInterval = 3600
        // Never fetched, never tried.
        #expect(RatesService.shouldRefresh(now: now, lastFetchedAt: nil, lastAttemptAt: nil))
        // Fresh rates.
        #expect(!RatesService.shouldRefresh(now: now, lastFetchedAt: now - hour, lastAttemptAt: now - hour))
        // Stale rates, last attempt failed 5 minutes ago: wait.
        #expect(!RatesService.shouldRefresh(now: now, lastFetchedAt: now - 30 * hour, lastAttemptAt: now - 300))
        #expect(!RatesService.shouldRefresh(now: now, lastFetchedAt: nil, lastAttemptAt: now - 300))
        // ...and retry after 15 minutes.
        #expect(RatesService.shouldRefresh(now: now, lastFetchedAt: now - 30 * hour, lastAttemptAt: now - 16 * 60))
        // Cache stamped in the future (clock moved back) is treated as stale.
        #expect(RatesService.shouldRefresh(now: now, lastFetchedAt: now + 48 * hour, lastAttemptAt: nil))
    }
}
