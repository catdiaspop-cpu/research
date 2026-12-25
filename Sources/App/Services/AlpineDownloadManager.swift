import Foundation
import Combine

enum DownloadState: Equatable {
    case idle
    case downloading
    case paused
    case completed
    case cached
    case failed(String)
    case extracting
    case ready
}

class AlpineDownloadManager: NSObject, ObservableObject {
    @Published var state: DownloadState = .idle
    @Published var progress: Double = 0
    @Published var extractionProgress: Double = 0
    @Published var bytesDownloaded: Int64 = 0
    @Published var totalBytes: Int64 = 0
    @Published var speedBytesPerSec: Double = 0
    @Published var etaSeconds: Double? = nil
    @Published var cacheSizeBytes: Int64 = 0
    @Published var rootfsSizeBytes: Int64 = 0
    @Published var lastError: String? = nil
    @Published var extractionEntries: Int = 0
    @Published var extractionBytes: Int64 = 0
    @Published var probeResult: RootFSProbeResult? = nil
    @Published var staticBusyboxDownloading: Bool = false
    @Published var staticBusyboxText: String? = nil
    @Published var selectedVersion: String

    let availableVersions = ["3.20.3", "3.20.2", "3.19.1"]

    var alpineVersion: String { selectedVersion }

    /// e.g. "3.20.3" -> "v3.20"
    var branch: String {
        let parts = selectedVersion.split(separator: ".")
        if parts.count >= 2 { return "v\(parts[0]).\(parts[1])" }
        return "v3.20"
    }

    var alpineURLString: String {
        "https://dl-cdn.alpinelinux.org/alpine/\(branch)/releases/aarch64/alpine-minirootfs-\(selectedVersion)-aarch64.tar.gz"
    }

    var fileName: String { "alpine-minirootfs-\(selectedVersion)-aarch64.tar.gz" }

    var statusText: String {
        switch state {
        case .idle: return "Не загружен"
        case .downloading: return "Загрузка…"
        case .paused: return "Пауза"
        case .completed: return "Загружен"
        case .cached: return "В кэше"
        case .extracting: return "Распаковка…"
        case .ready: return "Готов к работе"
        case .failed: return "Ошибка"
        }
    }

    var isReady: Bool { state == .ready }

    var isFailed: Bool {
        if case .failed = state { return true }
        return false
    }

    private var session: URLSession!
    private var dataTask: URLSessionDataTask?
    private var outputStream: OutputStream?
    private var lastUpdateTime: Date?
    private var lastBytes: Int64 = 0
    private var resumeOffset: Int64 = 0
    private var lastStatusCode: Int = 0

    var cacheDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Alpine/cache", isDirectory: true)
    }

    var rootfsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Alpine/rootfs", isDirectory: true)
    }

    var cachedFileURL: URL { cacheDirectory.appendingPathComponent(fileName) }

    var readyMarkerURL: URL { rootfsDirectory.appendingPathComponent(".alpine-ready") }

    override init() {
        let saved = UserDefaults.standard.string(forKey: "alpineVersion") ?? "3.20.3"
        selectedVersion = ["3.20.3", "3.20.2", "3.19.1"].contains(saved) ? saved : "3.20.3"
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        createDirectories()
        checkCache()
    }

    func selectVersion(_ version: String) {
        guard version != selectedVersion, state != .downloading else { return }
        selectedVersion = version
        UserDefaults.standard.set(version, forKey: "alpineVersion")
        progress = 0
        bytesDownloaded = 0
        totalBytes = 0
        extractionProgress = 0
        lastError = nil
        checkCache()
    }

    func createDirectories() {
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: rootfsDirectory, withIntermediateDirectories: true)
    }

    func fileSize(at url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }

    func directorySize(at url: URL) -> Int64 {
        var total: Int64 = 0
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]
        ) else { return 0 }
        for object in enumerator {
            guard let fileURL = object as? URL else { continue }
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    func checkCache() {
        createDirectories()
        updateSizes()

        if FileManager.default.fileExists(atPath: readyMarkerURL.path) {
            let markerText = (try? String(contentsOf: readyMarkerURL, encoding: .utf8)) ?? ""
            if markerText.contains(alpineVersion) || markerText.isEmpty {
                state = .ready
                progress = 1.0
                extractionProgress = 1.0
                let cached = fileSize(at: cachedFileURL)
                bytesDownloaded = cached
                totalBytes = cached
                probeResult = RootFSProbe.inspect(rootfs: rootfsDirectory)
                return
            }
            // Маркер от другой версии Alpine — RootFS не соответствует выбранной версии
            probeResult = nil
        }

        let cached = fileSize(at: cachedFileURL)
        if cached > 1_000_000 {
            state = .cached
            progress = 1.0
            bytesDownloaded = cached
            totalBytes = cached
            return
        }

        if cached > 0 {
            bytesDownloaded = cached
        }
        if state != .downloading {
            state = .idle
            if cached == 0 { progress = 0 }
        }
    }

    func updateSizes() {
        cacheSizeBytes = directorySize(at: cacheDirectory)
        rootfsSizeBytes = directorySize(at: rootfsDirectory)
    }

    func startDownload() {
        guard state != .downloading, state != .extracting else { return }

        if state == .cached || state == .completed || state == .ready {
            extractIfNeeded()
            return
        }

        guard let url = URL(string: alpineURLString) else {
            state = .failed("Неверный адрес загрузки")
            return
        }

        // Resume: partial file on disk -> Range request + append mode
        let existing = fileSize(at: cachedFileURL)
        resumeOffset = existing
        bytesDownloaded = existing
        let append = existing > 0

        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 60
        if append {
            request.setValue("bytes=\(existing)-", forHTTPHeaderField: "Range")
        }

        if !append {
            try? FileManager.default.removeItem(at: cachedFileURL)
        }
        outputStream = OutputStream(url: cachedFileURL, append: append)
        outputStream?.open()

        lastUpdateTime = Date()
        lastBytes = bytesDownloaded
        lastStatusCode = 0
        state = .downloading
        lastError = nil
        speedBytesPerSec = 0
        etaSeconds = nil

        dataTask = session.dataTask(with: request)
        dataTask?.resume()
    }

    func pauseDownload() {
        guard state == .downloading else { return }
        state = .paused
        speedBytesPerSec = 0
        etaSeconds = nil
        dataTask?.cancel()
        dataTask = nil
        outputStream?.close()
        outputStream = nil
        updateSizes()
    }

    func resumeDownload() { startDownload() }

    func cancelDownload() {
        dataTask?.cancel()
        dataTask = nil
        outputStream?.close()
        outputStream = nil
        speedBytesPerSec = 0
        etaSeconds = nil
        if state == .downloading || state == .paused {
            state = .idle
        }
        updateSizes()
    }

    func clearCache() {
        cancelDownload()
        try? FileManager.default.removeItem(at: cachedFileURL)
        try? FileManager.default.removeItem(at: readyMarkerURL)
        progress = 0
        extractionProgress = 0
        extractionEntries = 0
        extractionBytes = 0
        probeResult = nil
        bytesDownloaded = 0
        totalBytes = 0
        lastError = nil
        state = .idle
        updateSizes()
        checkCache()
    }

    func clearAll() {
        cancelDownload()
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.removeItem(at: rootfsDirectory)
        createDirectories()
        progress = 0
        extractionProgress = 0
        extractionEntries = 0
        extractionBytes = 0
        probeResult = nil
        bytesDownloaded = 0
        totalBytes = 0
        cacheSizeBytes = 0
        rootfsSizeBytes = 0
        lastError = nil
        state = .idle
    }

    /// Статичный aarch64 busybox из пакета Alpine busybox-static (1.36.1-r31, ~640 КБ):
    /// запускается без интерпретатора, первой же проверкой настоящего запуска run.
    var staticBusyboxURLString: String {
        "https://dl-cdn.alpinelinux.org/alpine/v3.20/main/aarch64/busybox-static-1.36.1-r31.apk"
    }

    var staticBusyboxInstalled: Bool {
        FileManager.default.fileExists(atPath: rootfsDirectory.appendingPathComponent("bin/busybox-static").path)
    }

    /// Каталог AOT-кэша переведённых образов (рядом с rootfs, в Documents/Alpine/).
    var aotCacheDirectory: URL {
        rootfsDirectory.deletingLastPathComponent().appendingPathComponent("aot-cache", isDirectory: true)
    }

    func clearAOTCache() {
        let url = aotCacheDirectory
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        updateSizes()
    }

    func downloadStaticBusybox() {
        guard !staticBusyboxDownloading else { return }
        staticBusyboxDownloading = true
        staticBusyboxText = "Скачивание busybox-static…"
        guard let url = URL(string: staticBusyboxURLString) else {
            staticBusyboxDownloading = false
            staticBusyboxText = "Битый URL пакета"
            return
        }
        let rootfs = rootfsDirectory
        URLSession.shared.dataTask(with: url) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.staticBusyboxDownloading = false
                guard let data = data, error == nil else {
                    self.staticBusyboxText = "Ошибка сети: \(error?.localizedDescription ?? "нет данных")"
                    return
                }
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    self.staticBusyboxText = "Сервер ответил HTTP \(http.statusCode) вместо пакета"
                    return
                }
                guard data.count > 18, data[0] == 0x1F, data[1] == 0x8B else {
                    let snippet = String(decoding: data.prefix(60), as: UTF8.self)
                    self.staticBusyboxText = "Сервер отдал не архив: \(snippet)"
                    return
                }
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("busybox-apk-\(UUID().uuidString)", isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                    _ = try GzipTarExtractor().extract(data: data, to: tmp) { _, _, _ in }
                    let fm = FileManager.default
                    var allURLs: [URL] = []
                    if let enumerator = fm.enumerator(at: tmp, includingPropertiesForKeys: nil) {
                        for case let fileURL as URL in enumerator {
                            allURLs.append(fileURL)
                        }
                    }
                    func fileSizeOf(_ url: URL) -> Int64 {
                        ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
                    }
                    let regularFiles = allURLs.filter { fileSizeOf($0) > 0 }
                    var found = regularFiles.first { $0.lastPathComponent.contains("busybox") }
                    if found == nil {
                        // Запасной вариант: самый большой файл пакета — это и есть бинарь.
                        found = regularFiles.max(by: { fileSizeOf($0) < fileSizeOf($1) })
                    }
                    guard let source = found else {
                        let listing = allURLs
                            .map { $0.path.replacingOccurrences(of: tmp.path, with: "") }
                            .prefix(40)
                            .joined(separator: ", ")
                        self.staticBusyboxText = "В пакете не нашёлся busybox. Внутри только: \(listing.isEmpty ? "(пусто)" : listing)"
                        return
                    }
                    // Если busybox в пакете симлинк — копируем настоящий файл, а не ссылку.
                    var sourceToCopy = source
                    if let target = try? fm.destinationOfSymbolicLink(atPath: source.path) {
                        let resolved = target.hasPrefix("/")
                            ? URL(fileURLWithPath: target)
                            : source.deletingLastPathComponent().appendingPathComponent(target)
                        if fm.fileExists(atPath: resolved.path) {
                            sourceToCopy = resolved
                        }
                    }
                    let binDir = rootfs.appendingPathComponent("bin", isDirectory: true)
                    try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
                    let dest = binDir.appendingPathComponent("busybox-static")
                    if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                    try fm.copyItem(at: sourceToCopy, to: dest)
                    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
                    self.staticBusyboxText = "Готов: /bin/busybox-static. Запуск в терминале: run /bin/busybox-static ls /"
                    self.runProbe()
                    self.updateSizes()
                } catch {
                    if let tarError = error as? TarError {
                        self.staticBusyboxText = "Ошибка распаковки apk: \(tarError.messageText)"
                    } else {
                        self.staticBusyboxText = "Ошибка установки: \(error.localizedDescription)"
                    }
                }
            }
        }.resume()
    }

    func runProbe() {
        guard FileManager.default.fileExists(atPath: rootfsDirectory.path) else { return }
        probeResult = RootFSProbe.inspect(rootfs: rootfsDirectory)
    }

    func extractIfNeeded() {
        guard fileSize(at: cachedFileURL) > 0 else { return }
        if FileManager.default.fileExists(atPath: readyMarkerURL.path) {
            let markerText = (try? String(contentsOf: readyMarkerURL, encoding: .utf8)) ?? ""
            if markerText.contains(alpineVersion) || markerText.isEmpty {
                if state != .ready {
                    state = .ready
                    extractionProgress = 1.0
                    progress = 1.0
                    updateSizes()
                    runProbe()
                }
                return
            }
        }
        state = .extracting
        extractionProgress = 0
        extractionEntries = 0
        extractionBytes = 0
        lastError = nil

        let sourceURL = cachedFileURL
        let destinationURL = rootfsDirectory
        let markerURL = readyMarkerURL
        let version = alpineVersion

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                // Чистый старт: старая RootFS не должна смешиваться с новой
                try? FileManager.default.removeItem(at: destinationURL)
                try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true, attributes: nil)
                let data = try Data(contentsOf: sourceURL)
                let extractor = GzipTarExtractor()
                var lastReported: Double = -1
                let result = try extractor.extract(data: data, to: destinationURL) { progressValue, entries, bytes in
                    if progressValue - lastReported < 0.002 && progressValue < 1.0 { return }
                    lastReported = progressValue
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self else { return }
                        self.extractionProgress = progressValue
                        self.extractionEntries = entries
                        self.extractionBytes = bytes
                    }
                }
                let probeCheck = RootFSProbe.inspect(rootfs: destinationURL)
                guard probeCheck.busyboxLinuxPath != nil else {
                    let binURL = destinationURL.appendingPathComponent("bin")
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: binURL.path)) ?? []
                    throw TarError.message("В распакованном RootFS не найден busybox. В /bin: \(names.prefix(20).joined(separator: ", "))")
                }
                try "Alpine \(version) ready\nentries=\(result.entries)\n".write(to: markerURL, atomically: true, encoding: .utf8)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.state = .ready
                    self.progress = 1.0
                    self.extractionProgress = 1.0
                    self.extractionEntries = result.entries
                    self.extractionBytes = result.bytes
                    self.updateSizes()
                    self.runProbe()
                }
            } catch {
                let message: String
                if let tarError = error as? TarError {
                    message = tarError.messageText
                } else {
                    message = error.localizedDescription
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.state = .failed("Ошибка распаковки: \(message)")
                    self.lastError = "Ошибка распаковки: \(message)"
                    self.extractionProgress = 0
                    self.updateSizes()
                }
            }
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let value = Double(bytes)
        if value < 1024 { return "\(bytes) B" }
        if value < 1024 * 1024 { return String(format: "%.1f KB", value / 1024) }
        if value < 1024 * 1024 * 1024 { return String(format: "%.2f MB", value / (1024 * 1024)) }
        return String(format: "%.2f GB", value / (1024 * 1024 * 1024))
    }

    var formattedSpeed: String {
        if speedBytesPerSec < 1024 { return "\(Int(speedBytesPerSec)) B/s" }
        if speedBytesPerSec < 1024 * 1024 { return String(format: "%.1f KB/s", speedBytesPerSec / 1024) }
        return String(format: "%.1f MB/s", speedBytesPerSec / (1024 * 1024))
    }

    var formattedETA: String {
        guard let eta = etaSeconds, eta.isFinite, eta >= 0 else { return "—" }
        if eta < 60 { return "\(Int(eta)) сек" }
        if eta < 3600 { return "\(Int(eta / 60)) мин \(Int(eta.truncatingRemainder(dividingBy: 60))) сек" }
        return "\(Int(eta / 3600)) ч \(Int((eta.truncatingRemainder(dividingBy: 3600)) / 60)) мин"
    }

    var formattedSize: String { Self.formatBytes(bytesDownloaded) }
    var formattedTotal: String { totalBytes > 0 ? Self.formatBytes(totalBytes) : "—" }
    var formattedCacheSize: String { Self.formatBytes(cacheSizeBytes) }
    var formattedRootfsSize: String { Self.formatBytes(rootfsSizeBytes) }
    var formattedUsed: String { Self.formatBytes(cacheSizeBytes + rootfsSizeBytes) }
}

// MARK: - URLSession Delegate

extension AlpineDownloadManager: URLSessionDelegate, URLSessionDataDelegate {
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition, URLRequest?) -> Void) {
        if let http = response as? HTTPURLResponse {
            lastStatusCode = http.statusCode
            let contentLength = response.expectedContentLength
            let offset = resumeOffset
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if http.statusCode == 206 {
                    if contentLength > 0 { self.totalBytes = offset + contentLength }
                } else if http.statusCode == 200 {
                    if contentLength > 0 { self.totalBytes = contentLength }
                    // Server ignored Range: restart file from scratch to avoid corruption
                    if offset > 0 {
                        self.outputStream?.close()
                        try? FileManager.default.removeItem(at: self.cachedFileURL)
                        self.outputStream = OutputStream(url: self.cachedFileURL, append: false)
                        self.outputStream?.open()
                        self.bytesDownloaded = 0
                        self.resumeOffset = 0
                        self.progress = 0
                    }
                }
            }
        }
        completionHandler(.allow, nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let written = bytesWritten
        let expected = totalBytesExpectedToWrite
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.bytesDownloaded += written
            if self.totalBytes <= 0, expected > 0 {
                self.totalBytes = self.resumeOffset + expected
            }
            if self.totalBytes > 0 {
                self.progress = min(1.0, Double(self.bytesDownloaded) / Double(self.totalBytes))
            }
            let now = Date()
            if let last = self.lastUpdateTime {
                let dt = now.timeIntervalSince(last)
                if dt > 0.5 {
                    let delta = self.bytesDownloaded - self.lastBytes
                    if delta >= 0 { self.speedBytesPerSec = Double(delta) / dt }
                    self.lastBytes = self.bytesDownloaded
                    self.lastUpdateTime = now
                    if self.speedBytesPerSec > 0, self.totalBytes > self.bytesDownloaded {
                        self.etaSeconds = Double(self.totalBytes - self.bytesDownloaded) / self.speedBytesPerSec
                    } else {
                        self.etaSeconds = nil
                    }
                }
            }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let stream = outputStream, !data.isEmpty else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            let total = data.count
            while written < total {
                let n = stream.write(base.assumingMemoryBound(to: UInt8.self).advanced(by: written),
                                     maxLength: total - written)
                if n <= 0 { break }
                written += n
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        outputStream?.close()
        outputStream = nil
        let status = lastStatusCode
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.dataTask = nil
            if self.state == .paused { self.updateSizes(); return }
            if let error = error as NSError?, error.code != NSURLErrorCancelled {
                if self.state != .idle {
                    self.state = .failed(error.localizedDescription)
                    self.lastError = error.localizedDescription
                }
                self.speedBytesPerSec = 0
                return
            }
            if status >= 400 {
                self.state = .failed("Сервер вернул HTTP \(status)")
                self.lastError = "HTTP \(status)"
                return
            }
            if self.state == .idle { return }
            self.progress = 1.0
            self.speedBytesPerSec = 0
            self.etaSeconds = nil
            self.state = .completed
            self.updateSizes()
            self.extractIfNeeded()
        }
    }
}
