import Foundation
import Observation
import TallyCore

@MainActor
@Observable
final class RatesService {
    static let endpointURL = URL(string: "https://open.er-api.com/v6/latest/USD")!
    static let sourceDisplayURL = URL(string: "https://www.exchangerate-api.com")!
    static let maxPayloadBytes = 512_000
    nonisolated static let refreshIntervalSeconds: TimeInterval = 24 * 60 * 60
    /// After a failed attempt, wait this long before the next automatic one.
    nonisolated static let retryIntervalSeconds: TimeInterval = 15 * 60
    private static let autoUpdateDefaultsKey = "Tally.autoUpdateRates"

    private(set) var rates: CurrencyRates = .empty
    private(set) var lastFetchedAt: Date? = nil
    private(set) var isLoading: Bool = false
    private(set) var statusMessage: String? = nil
    private var lastAttemptAt: Date? = nil
    private var fetchTask: Task<Void, Never>? = nil

    var autoUpdateEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoUpdateEnabled, forKey: Self.autoUpdateDefaultsKey)
            if !autoUpdateEnabled {
                // Kill-switch: also drop a request that is already in flight.
                fetchTask?.cancel()
                fetchTask = nil
                statusMessage = "Обновление курсов отключено"
            } else {
                statusMessage = nil
                refreshIfStale()
            }
        }
    }

    private let cacheFileURL: URL
    private let session: URLSession

    init(baseDirectory: URL? = nil, session: URLSession? = nil) {
        let dir: URL
        if let baseDirectory {
            dir = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            dir = appSupport.appendingPathComponent("Tally", isDirectory: true)
        }
        self.cacheFileURL = dir.appendingPathComponent("rates-cache.json", isDirectory: false)

        if UserDefaults.standard.object(forKey: Self.autoUpdateDefaultsKey) == nil {
            self.autoUpdateEnabled = true
        } else {
            self.autoUpdateEnabled = UserDefaults.standard.bool(forKey: Self.autoUpdateDefaultsKey)
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 10
        config.waitsForConnectivity = false
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil
        self.session = session ?? URLSession(configuration: config)

        loadCache()
    }

    var formattedRateDate: String {
        // The date of the rates themselves, not of our download.
        if let apiDate = rates.date, !apiDate.isEmpty {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.timeZone = TimeZone(identifier: "UTC")
            parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
            guard let date = parser.date(from: apiDate) else { return apiDate }
            parser.dateFormat = "dd.MM.yyyy"
            return parser.string(from: date)
        }
        return "не загружены"
    }

    var hasRates: Bool {
        !rates.rates.isEmpty && rates.rates.count > 1
    }

    private func loadCache() {
        guard FileManager.default.fileExists(atPath: cacheFileURL.path) else { return }
        do {
            let data = try Data(contentsOf: cacheFileURL)
            let envelope = try JSONDecoder().decode(CachedRatesEnvelope.self, from: data)
            let decoded = try CurrencyRates.decode(from: envelope.rawJSON)
            self.rates = decoded
            self.lastFetchedAt = envelope.fetchedAt
        } catch {
            // Leave bad cache ignored without crashing; a fresh valid fetch will replace it.
            self.statusMessage = "Кэш курсов повреждён"
        }
    }

    func refreshIfStale() {
        guard autoUpdateEnabled, fetchTask == nil else { return }
        guard Self.shouldRefresh(now: Date(), lastFetchedAt: lastFetchedAt, lastAttemptAt: lastAttemptAt) else {
            return
        }
        fetchTask = Task { [weak self] in
            await self?.fetchRatesNow()
            self?.fetchTask = nil
        }
    }

    /// Daily refresh, but no more than one automatic retry per `retryIntervalSeconds` after a failure
    /// (the window is shown often, and offline every show used to start a new 10-second request).
    /// A fetch date in the future (clock moved back) counts as stale instead of fresh forever.
    nonisolated static func shouldRefresh(now: Date, lastFetchedAt: Date?, lastAttemptAt: Date?) -> Bool {
        if let lastAttemptAt, lastAttemptAt <= now, now.timeIntervalSince(lastAttemptAt) < retryIntervalSeconds {
            return false
        }
        guard let lastFetchedAt, lastFetchedAt <= now else { return true }
        return now.timeIntervalSince(lastFetchedAt) >= refreshIntervalSeconds
    }

    func fetchRatesNow() async {
        // Complete network kill-switch when "Обновлять курсы" is OFF.
        guard autoUpdateEnabled else {
            statusMessage = "Обновление курсов отключено"
            return
        }
        guard !isLoading else { return }

        isLoading = true
        lastAttemptAt = Date()
        statusMessage = "Обновление курсов…"
        defer { isLoading = false }

        var request = URLRequest(url: Self.endpointURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)

            // The switch may have been turned off while the request was in flight.
            guard autoUpdateEnabled, !Task.isCancelled else {
                statusMessage = "Обновление курсов отключено"
                return
            }

            guard let http = response as? HTTPURLResponse else {
                statusMessage = "Некорректный ответ сервера"
                return
            }
            guard http.statusCode == 200 else {
                statusMessage = "Ошибка сервера (код \(http.statusCode))"
                return
            }
            guard !data.isEmpty && data.count <= Self.maxPayloadBytes else {
                statusMessage = "Некорректный размер ответа сервера"
                return
            }

            let decoded = try CurrencyRates.decode(from: data)
            guard decoded.rate(for: "USD") != nil && decoded.rates.count >= 5 else {
                statusMessage = "Неполный список курсов в ответе"
                return
            }

            // Valid response: update memory and atomically save cache.
            let now = Date()
            let envelope = CachedRatesEnvelope(fetchedAt: now, rawJSON: data)
            let encoded = try JSONEncoder().encode(envelope)
            let dir = cacheFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try encoded.write(to: cacheFileURL, options: .atomic)

            self.rates = decoded
            self.lastFetchedAt = now
            self.statusMessage = "Курсы обновлены"
        } catch {
            if !autoUpdateEnabled {
                statusMessage = "Обновление курсов отключено"
            } else if hasRates {
                statusMessage = "Нет сети — используются сохранённые курсы"
            } else {
                statusMessage = "Не удалось загрузить курсы"
            }
        }
    }
}
