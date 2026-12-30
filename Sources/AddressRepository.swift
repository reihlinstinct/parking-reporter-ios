import Foundation

/// Region-shard fetcher. Receives only a static region-file ID, never GPS,
/// reporter data or an address string. Returns the raw shard bytes.
typealias AddressShardFetcher = (String) throws -> Data

/// Offline-first verified address repository. Faithful port of Android
/// municipal/OnlineStreetDirectory.kt: a pinned index selects required
/// geographic regions locally, cached region bytes are hash-verified, and a
/// whole-file import is the optional advanced path (never the default).
final class AddressRepository {
    private let directory: URL
    private let fetcher: AddressShardFetcher
    private let indexData: Data
    private let expectedIndexSha256: String
    private let lock = NSLock()
    private var cachedIndex: AddressShardIndex?
    private let importPin: String
    /// Eager and throwing (#232): a malformed import pin must fail construction
    /// instead of trapping on first use, and a stored `let` has no lazy-init race.
    private let imported: AddressFileCache

    /// - Parameter indexData: exact bytes of the bundled address-index.json.
    ///   In the app, load it from the app bundle; tests pass their own.
    /// - Parameter expectedIndexSha256: pin of those bytes. The shipped default is
    ///   the production pin; tests pass the pin of their synthetic index.
    init(directory: URL, indexData: Data,
         expectedIndexSha256: String = AddressDataPin.expectedIndexSha256,
         importPin: String = AddressDataPin.expectedFileSha256,
         fetcher: @escaping AddressShardFetcher) throws {
        self.directory = directory
        self.fetcher = fetcher
        self.indexData = indexData
        self.expectedIndexSha256 = expectedIndexSha256
        self.importPin = importPin
        if !FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        // Like Android's noBackupFilesDir: caches never enter a device backup.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var cacheDirectory = directory
        try? cacheDirectory.setResourceValues(values)
        self.imported = try AddressFileCache(directory: directory, expectedSha256: importPin)
    }

    /// Bundled pinned index bytes of the shipped app.
    static func bundledIndexData(bundle: Bundle? = nil) throws -> Data {
        let bundle = bundle ?? Bundle(for: RepositoryBundleToken.self)
        guard let url = bundle.url(forResource: "address-index", withExtension: "json") else {
            throw AddressError.unavailable("Address index unavailable")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard AddressDataPin.sha256Hex(data) == AddressDataPin.expectedIndexSha256 else {
            throw AddressError.mismatch
        }
        return data
    }

    /// Default network fetcher: fixed base URL, no redirects, GET only. The body is received through
    /// a delegate-driven task (no completion handler), so the byte cap is enforced on each received
    /// chunk and the transfer is cancelled the moment it is exceeded. A declared Content-Length above
    /// the cap is refused before any body arrives.
    /// - Parameter configuration: tests pass a stubbed configuration; production uses the default.
    static func liveFetcher(configuration: URLSessionConfiguration? = nil,
                            maxBytes: Int = AddressFileCache.maxBytes) -> AddressShardFetcher {
        return { id in
            guard let url = URL(string: AddressDataPin.shardBaseURL + id + ".json") else {
                throw AddressError.invalidInput("Malformed region id.")
            }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            let config: URLSessionConfiguration
            if let configuration = configuration {
                config = configuration
            } else {
                config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 15
                config.timeoutIntervalForResource = 30
                config.requestCachePolicy = .reloadIgnoringLocalCacheData
            }
            let download = BoundedShardDownload(maxBytes: maxBytes)
            let session = URLSession(configuration: config, delegate: download, delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let task = session.dataTask(with: request)
            task.resume()
            if download.wait(seconds: 40) == .timedOut { task.cancel() }
            return try download.result().get()
        }
    }

    private func index() throws -> AddressShardIndex {
        lock.lock()
        if let cachedIndex = cachedIndex { lock.unlock(); return cachedIndex }
        lock.unlock()
        guard AddressDataPin.sha256Hex(indexData) == expectedIndexSha256 else {
            throw AddressError.mismatch
        }
        let parsed = try AddressShardIndex(json: String(decoding: indexData, as: UTF8.self))
        lock.lock()
        cachedIndex = parsed
        lock.unlock()
        return parsed
    }

    /// Warm the index-only directory on the caller's background queue.
    func prepare() throws { _ = try index().suggestStreets("") }

    /// Optional advanced whole-file import (bounded and pinned, never the default).
    func importLocal(_ input: InputStream) throws { try imported.store(input) }

    func clear() throws {
        try imported.clear()
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(atPath: directory.path) else { return }
        for file in files where file.hasPrefix("region-") {
            guard (try? manager.removeItem(at: directory.appendingPathComponent(file))) != nil ||
                !manager.fileExists(atPath: directory.appendingPathComponent(file).path) else {
                throw AddressError.unavailable("Address cache removal failed")
            }
        }
    }

    /// Refresh clears cached region files. The next lookup downloads only its required regions.
    func refresh() throws { try clear(); try prepare() }

    func loadForStreets(_ names: [String]) throws -> StreetDirectory {
        if imported.available() {
            let bytes = try imported.verifiedBytes()
            return try StreetDirectory.load(String(decoding: bytes, as: UTF8.self))
        }
        return try index().loadForStreets(names, document: document)
    }

    func suggestStreets(_ query: String, limit: Int = 5) throws -> [String] {
        try index().suggestStreets(query, limit: limit)
    }

    func loadForLocation(latitude: Double, longitude: Double) throws -> StreetDirectory {
        if imported.available() {
            let bytes = try imported.verifiedBytes()
            return try StreetDirectory.load(String(decoding: bytes, as: UTF8.self))
        }
        return try index().loadForLocation(latitude: latitude, longitude: longitude, document: document)
    }

    private func document(_ id: String) throws -> [String: Any] {
        guard let shard = try index().shards.first(where: { $0.id == id }) else {
            throw AddressError.invalidInput("Unknown address region.")
        }
        let cache = try AddressFileCache(directory: directory, name: "region-\(id).json", expectedSha256: shard.sha256)
        if !cache.available() {
            let data = try fetcher(id)
            try cache.store(InputStream(data: data))
        }
        let bytes = try cache.verifiedBytes()
        guard let root = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              (root["version"] as? NSNumber)?.intValue == 1 else {
            throw AddressError.invalidInput("Malformed region document.")
        }
        return root
    }
}

private final class RepositoryBundleToken {}

/// Refuses redirects (Android client: followRedirects(false), followSslRedirects(false)), accepts
/// only HTTP 200 and bounds the accumulated body while it is received, cancelling as soon as the cap
/// is exceeded. The first outcome wins; later callbacks from a cancelled task are ignored.
private final class BoundedShardDownload: NSObject, URLSessionDataDelegate {
    private let maxBytes: Int
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var buffer = Data()
    private var outcome: Result<Data, Error>?

    init(maxBytes: Int) { self.maxBytes = maxBytes }

    func wait(seconds: TimeInterval) -> DispatchTimeoutResult {
        semaphore.wait(timeout: .now() + seconds)
    }

    func result() -> Result<Data, Error> {
        lock.lock(); defer { lock.unlock() }
        return outcome ?? .failure(AddressError.unavailable("Address region unavailable"))
    }

    private func settle(_ value: Result<Data, Error>) {
        lock.lock(); defer { lock.unlock() }
        guard outcome == nil else { return }
        outcome = value
        semaphore.signal()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            settle(.failure(AddressError.unavailable("Address region unavailable")))
            completionHandler(.cancel)
            return
        }
        if http.expectedContentLength > Int64(maxBytes) {
            settle(.failure(AddressError.tooLarge))
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if outcome != nil { lock.unlock(); return }
        buffer.append(data)
        let exceeded = buffer.count > maxBytes
        if exceeded { buffer = Data() }
        lock.unlock()
        if exceeded {
            settle(.failure(AddressError.tooLarge))
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error { settle(.failure(error)); return }
        lock.lock(); let body = buffer; lock.unlock()
        settle(.success(body))
    }
}
