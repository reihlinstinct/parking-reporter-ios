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
    private lazy var imported = try! AddressFileCache(directory: directory, expectedSha256: importPin)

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

    /// Default network fetcher: fixed base URL, no redirects, bounded body, GET only.
    static func liveFetcher(session: URLSession? = nil) -> AddressShardFetcher {
        let delegate = ShardFetchDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = session ?? URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        return { id in
            guard let url = URL(string: AddressDataPin.shardBaseURL + id + ".json") else {
                throw AddressError.invalidInput("Malformed region id.")
            }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            var result: Result<Data, Error> = .failure(AddressError.unavailable("Address region unavailable"))
            let semaphore = DispatchSemaphore(value: 0)
            let task = session.dataTask(with: request) { data, response, error in
                defer { semaphore.signal() }
                if let error = error { result = .failure(error); return }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200, let data = data else {
                    result = .failure(AddressError.unavailable("Address region unavailable")); return
                }
                guard data.count <= AddressFileCache.maxBytes else {
                    result = .failure(AddressError.tooLarge); return
                }
                result = .success(data)
            }
            task.resume()
            if semaphore.wait(timeout: .now() + 40) == .timedOut { task.cancel() }
            return try result.get()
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

/// Refuses redirects (Android client: followRedirects(false), followSslRedirects(false))
/// and bounds the accumulated body.
private final class ShardFetchDelegate: NSObject, URLSessionDataDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if dataTask.countOfBytesReceived > Int64(AddressFileCache.maxBytes) ||
            (dataTask.response?.expectedContentLength ?? 0) > Int64(AddressFileCache.maxBytes) {
            dataTask.cancel()
        }
    }
}
