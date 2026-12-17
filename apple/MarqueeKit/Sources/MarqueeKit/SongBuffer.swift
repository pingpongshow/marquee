import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// The song playing and the one after it, held whole in memory (MUSIC-13), so a dropout of the
/// connection doesn't stop the music: the next song plays from memory once it's all here, and
/// the song playing carries on from memory where its stream was lost. Nothing is written to
/// the device, and a song is let go as soon as it's neither playing nor next.
///
/// A download that breaks resumes where it stopped (or starts again, for music converted on the
/// server, which can't be resumed part-way), and keeps trying for as long as its song is wanted.
@MainActor
final class SongBuffer {
    /// Memory for both songs together; a song that won't fit isn't held (it streams as before).
    /// Lossless songs are 20–50 MB (a long one more); on mobile data songs come converted to
    /// AAC, about 8 MB.
    static let limitBytes = 150 * 1024 * 1024

    private final class Song {
        let url: URL
        var data = Data()
        var length: Int?
        var mime: String?
        var complete = false
        var task: Task<Void, Never>?
        init(url: URL) { self.url = url }
    }

    private var songs: [Int: Song] = [:]
    /// Called when an entry's song is all in memory.
    var onComplete: ((Int) -> Void)?

    /// Starts holding an entry's song (a playback session's stream address), unless it already is.
    func fetch(entry: Int, from url: URL) {
        if let s = songs[entry], s.url == url { return }
        songs[entry]?.task?.cancel()
        let song = Song(url: url)
        songs[entry] = song
        song.task = Task { [weak self] in await self?.download(song, entry: entry) }
    }

    /// Lets go of every song but these entries'.
    func keep(only entries: Set<Int>) {
        for (e, s) in songs where !entries.contains(e) {
            s.task?.cancel()
            songs[e] = nil
        }
    }

    func isComplete(_ entry: Int) -> Bool { songs[entry]?.complete == true }

    /// The memory address an item made here plays from.
    static func isMemory(_ url: URL) -> Bool { url.scheme == Self.scheme }

    /// A player item for an entry's song, played from memory; nil until it's all here.
    func item(for entry: Int) -> AVPlayerItem? {
        guard let s = songs[entry], s.complete, let uti = s.mime.flatMap({ UTType(mimeType: $0)?.identifier }) else { return nil }
        let asset = AVURLAsset(url: URL(string: "\(Self.scheme)://song/\(entry)")!)
        let loader = MemoryLoader(data: s.data, contentType: uti)
        asset.resourceLoader.setDelegate(loader, queue: MemoryLoader.queue)
        // The asset holds its loader's delegate weakly: the item keeps it.
        objc_setAssociatedObject(asset, &MemoryLoader.key, loader, .OBJC_ASSOCIATION_RETAIN)
        return AVPlayerItem(asset: asset)
    }

    /// Another item for a memory address (a crossfade's tail of the song playing).
    func item(for url: URL) -> AVPlayerItem? {
        guard Self.isMemory(url), let e = Int(url.lastPathComponent) else { return nil }
        return item(for: e)
    }

    private static let scheme = "marquee-memory"

    /// Bytes held (or about to be) by every song but one.
    private func heldBytes(besides entry: Int) -> Int {
        songs.filter { $0.key != entry }.values.reduce(0) { $0 + max($1.data.count, $1.length ?? 0) }
    }

    private func download(_ song: Song, entry: Int) async {
        var pause = 2.0
        while !Task.isCancelled, songs[entry] === song, !song.complete {
            var request = URLRequest(url: song.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            let from = song.data.count
            if from > 0 { request.setValue("bytes=\(from)-", forHTTPHeaderField: "Range") }
            let room = Self.limitBytes - heldBytes(besides: entry) - from
            let got = await Fetch.run(request, limit: room)
            guard !Task.isCancelled, songs[entry] === song else { return }
            if let http = got.response {
                guard (200..<300).contains(http.statusCode), let mime = http.mimeType, UTType(mimeType: mime)?.conforms(to: .audio) == true, !got.tooBig else {
                    // The session ended (404/410), the server refused, it can't be played from
                    // memory, or it's too big: it streams as before.
                    songs[entry] = nil
                    return
                }
                if http.statusCode == 200 {
                    song.data = got.data // from the top (a fresh start, or the server can't resume)
                    if http.expectedContentLength > 0 { song.length = Int(http.expectedContentLength) }
                } else {
                    song.data.append(got.data)
                }
                song.mime = song.mime ?? mime
            }
            if got.error == nil, song.length.map({ song.data.count >= $0 }) ?? true {
                song.complete = true
                onComplete?(entry)
                return
            }
            // Cut short: converted music (no length, can't resume part-way) starts again; a file
            // resumes where it stopped.
            if song.length == nil { song.data = Data() }
            if got.error == nil { continue }
            try? await Task.sleep(for: .seconds(pause))
            pause = min(pause * 1.5, 15)
        }
    }
}

/// One download into memory, off the main thread: what arrived, even if it broke off.
private final class Fetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Result: Sendable {
        var response: HTTPURLResponse?
        var data = Data()
        var error: Error?
        var tooBig = false
    }

    private let lock = NSLock()
    private var result = Result()
    private let limit: Int
    private var continuation: CheckedContinuation<Result, Never>?

    private init(limit: Int) { self.limit = limit }

    static func run(_ request: URLRequest, limit: Int) async -> Result {
        let fetch = Fetch(limit: limit)
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: fetch, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                fetch.lock.withLock { fetch.continuation = c }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let http = response as? HTTPURLResponse
        let over = response.expectedContentLength > Int64(limit)
        lock.withLock {
            result.response = http
            result.tooBig = over
        }
        completionHandler(over || !(200..<300).contains(http?.statusCode ?? 0) ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let over = lock.withLock {
            result.data.append(data)
            if result.data.count > limit { result.tooBig = true }
            return result.tooBig
        }
        if over { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (c, r) = lock.withLock { () -> (CheckedContinuation<Result, Never>?, Result) in
            result.error = error
            defer { continuation = nil }
            return (continuation, result)
        }
        c?.resume(returning: r)
    }
}

/// Serves a song held in memory to the player.
private final class MemoryLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let queue = DispatchQueue(label: "app.marquee.song-buffer")
    nonisolated(unsafe) static var key: UInt8 = 0
    let data: Data
    let contentType: String

    init(data: Data, contentType: String) {
        self.data = data
        self.contentType = contentType
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if let info = request.contentInformationRequest {
            info.contentType = contentType
            info.contentLength = Int64(data.count)
            info.isByteRangeAccessSupported = true
        }
        if let d = request.dataRequest {
            let start = Int(d.currentOffset)
            let end = d.requestsAllDataToEndOfResource ? data.count : min(data.count, Int(d.requestedOffset) + d.requestedLength)
            if start < end { d.respond(with: data.subdata(in: start..<end)) }
        }
        request.finishLoading()
        return true
    }
}
