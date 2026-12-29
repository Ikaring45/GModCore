import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum SourceWorkshopError: Error, Equatable, Sendable {
    case invalidID, unavailable, wrongGame, notPublic, requiresSteam, invalidArchive, tooLarge, network
}

/// A published Workshop item is not necessarily a URL-addressable file.
/// UGC manifest handles must be resolved by Steam, never treated as CDN URLs.
public struct SourceWorkshopItem: Sendable, Equatable {
    public let id: UInt64
    public let title: String
    public let size: Int?
    public let updated: UInt64
    public let contentURL: URL?
    /// Creator repositories are separate releases, selected explicitly in the UI.
    public var authorRepository: String? {
        switch id {
        case 160250458: return "wiremod/wire"
        case 104691717: return "CapsAdmin/pac3"
        default: return nil
        }
    }
    let description: String?
    let tags: String?
    let previewURL: String?
    let numericFields: [String:UInt64]
    public var direct: Bool { contentURL != nil }
    public var page: URL { URL(string:"https://steamcommunity.com/sharedfiles/filedetails/?id=\(id)")! }
}

/// Associate public metadata with the exact file returned to the picker.
/// No background requests from mounted Lua, and no metadata for other files
/// that happen to end in the same Workshop ID.
private final class WorkshopSelections: @unchecked Sendable {
    private let lock = NSLock()
    private var recent: [(URL, SourceWorkshopItem)] = []
    func insert(_ item: SourceWorkshopItem, for url: URL) {
        lock.lock()
        defer { lock.unlock() }
        if recent.count == 512 { recent.removeFirst() }
        recent.append((url.standardizedFileURL,item))
    }
    func item(for url: URL) -> SourceWorkshopItem? {
        lock.lock()
        defer { lock.unlock() }
        return recent.last { $0.0 == url.standardizedFileURL }?.1
    }
}

public enum SourceWorkshop {
    private static let selections = WorkshopSelections()
    public static func remember(_ item: SourceWorkshopItem, file: URL) {
        selections.insert(item,for:file)
    }
    static func selectedItem(for url: URL) -> SourceWorkshopItem? { selections.item(for: url) }

    public static let limit = 256 * 1024 * 1024
    static let details = URL(string:"https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/")!

    public static func itemID(_ input: String) throws -> UInt64 {
        let text = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard text.utf8.count <= 2048 else { throw SourceWorkshopError.invalidID }
        var field = text
        if let url = URLComponents(string:text), let scheme = url.scheme?.lowercased() {
            guard ["http","https"].contains(scheme), url.user == nil, url.password == nil, url.port == nil,
                  ["steamcommunity.com","www.steamcommunity.com"].contains(url.host?.lowercased() ?? ""),
                  ["/sharedfiles/filedetails", "/workshop/filedetails"].contains(
                    url.path.hasSuffix("/") ? String(url.path.dropLast()) : url.path),
                  let ids = url.queryItems?.filter({ $0.name == "id" }), ids.count == 1,
                  let raw = ids.first?.value else { throw SourceWorkshopError.invalidID }
            field = raw
        }
        guard field.utf8.allSatisfy({ (48...57).contains($0) }), let id = UInt64(field), id > 0 else {
            throw SourceWorkshopError.invalidID
        }
        return id
    }

    static func contentURL(_ text: String) -> URL? {
        guard text.utf8.count <= 8192, var url = URLComponents(string:text),
              ["http","https"].contains(url.scheme?.lowercased() ?? ""),
              url.port == nil, url.user == nil, url.password == nil,
              let host = url.host?.lowercased(),
              ["steamusercontent.com","steamuserimages-a.akamaihd.net","steamcdn-a.akamaihd.net",
               "steamcontent.com","steamstatic.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              url.path.hasPrefix("/ugc/") || url.path.hasPrefix("/workshop/") else { return nil }
        url.scheme = "https"
        return url.url
    }

    static func uint(_ value: Any?) -> UInt64? {
        if let string = value as? String { return UInt64(string) }
        if let number = value as? NSNumber { return UInt64(number.stringValue) }
        return nil
    }

    static func validatePublicItem(_ item: [String:Any]) throws {
        guard uint(item["result"]) == 1 else { throw SourceWorkshopError.unavailable }
        guard uint(item["consumer_app_id"]) == 4000 else { throw SourceWorkshopError.wrongGame }
        guard uint(item["visibility"]) == 0, (item["banned"] as? Bool) != true else {
            throw SourceWorkshopError.notPublic
        }
    }

    /// Steam also publishes collections as items whose "file" is the cover
    /// image. They can have a nonzero size and an otherwise valid UGC URL.
    static func hasPreviewAsFile(_ item: [String:Any]) -> Bool {
        if let handle = uint(item["hcontent_file"]), handle != 0,
           handle == uint(item["hcontent_preview"]) { return true }
        guard let url = item["file_url"] as? String, !url.isEmpty else { return false }
        return url == item["preview_url"] as? String
    }

    static func decodeDetails(_ data: Data, id: UInt64) throws -> SourceWorkshopItem {
        guard data.count <= 1_048_576,
              let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let response = root["response"] as? [String:Any],
              let rows = response["publishedfiledetails"] as? [[String:Any]], rows.count == 1,
              let item = rows.first, uint(item["publishedfileid"]) == id else {
            throw SourceWorkshopError.unavailable
        }
        try validatePublicItem(item)
        let previewOnly = hasPreviewAsFile(item)
        let size = previewOnly ? nil : uint(item["file_size"]).map { Int(clamping:$0) }
        if let size, size > limit { throw SourceWorkshopError.tooLarge }
        let url = previewOnly ? nil : contentURL(item["file_url"] as? String ?? "")
        let title = String((item["title"] as? String ?? String(id)).prefix(256))
        let description = (item["description"] as? String).map { String($0.prefix(16_384)) }
        let tags = (item["tags"] as? [[String:Any]])?.prefix(128).compactMap { entry in
            (entry["tag"] as? String).map { String($0.prefix(128)) }
        }.joined(separator:",")
        var numericFields: [String:UInt64] = [:]
        for (to,from) in [("created","time_created"),("owner","creator"),("fileid","hcontent_file"),
                          ("previewid","hcontent_preview"),("previewsize","preview_file_size")] {
            numericFields[to] = uint(item[from])
        }
        return SourceWorkshopItem(id:id,title:title,size:size,updated:uint(item["time_updated"]) ?? 0,
                                  contentURL:url,description:description,tags:tags,
                                  previewURL:(item["preview_url"] as? String).map { String($0.prefix(2048)) },
                                  numericFields:numericFields)
    }

    public static func lookup(_ input: String) async throws -> SourceWorkshopItem {
        let id = try itemID(input)
        var request = URLRequest(url:details)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField:"Content-Type")
        request.httpBody = Data("itemcount=1&publishedfileids%5B0%5D=\(id)".utf8)
        let data = try await WorkshopTransfer(maximum:1_048_576, content:false).run(request)
        return try decodeDetails(data,id:id)
    }

    public static func authorArchive(_ item: SourceWorkshopItem) async throws -> Data {
        guard let project = item.authorRepository,
              let url = URL(string:"https://codeload.github.com/\(project)/zip/refs/heads/master") else {
            throw SourceWorkshopError.unavailable
        }
        // No redirects or other hosts for source distributions.
        return try await WorkshopTransfer(maximum:limit,content:false).run(URLRequest(url:url))
    }

    public static func download(_ item: SourceWorkshopItem) async throws -> URL {
        guard let url = item.contentURL else { throw SourceWorkshopError.requiresSteam }
        let bytes = try await WorkshopTransfer(maximum:limit,content:true).run(URLRequest(url:url))
        try Task.checkCancellation()
        let folder = try FileManager.default.url(for:.cachesDirectory,in:.userDomainMask,
                                                  appropriateFor:nil,create:true)
            .appendingPathComponent("GarrysPAD-Workshop",isDirectory:true)
        return try save(bytes, item:item, in:folder)
    }

    public static func download(_ item: SourceWorkshopItem, into folder: URL, remaining: Int) async throws -> URL {
        guard let url = item.contentURL else { throw SourceWorkshopError.requiresSteam }
        guard remaining > 0, (item.size ?? 0) <= remaining else { throw SourceWorkshopError.tooLarge }
        let bytes = try await WorkshopTransfer(maximum:min(limit,remaining),content:true).run(URLRequest(url:url))
        return try save(bytes, item:item, in:folder, remaining:remaining)
    }

    static func save(_ data: Data, item: SourceWorkshopItem, in folder: URL, remaining: Int = limit) throws -> URL {
        guard data.count <= limit else { throw SourceWorkshopError.tooLarge }
        guard item.direct, item.size == nil || item.size == data.count else { throw SourceWorkshopError.invalidArchive }
        let raw: Data
        do {
            raw = try unpack(data, limit:min(limit, remaining))
            let archive = try GMLuaGMAArchive(data:raw)
            try archive.validateWorkshopPayload()
        } catch is CancellationError { throw CancellationError() }
          catch { throw SourceWorkshopError.invalidArchive }
        try Task.checkCancellation()
        // A new download never changes an already trusted mount in place.
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let file = folder.appendingPathComponent("\(UUID().uuidString)_\(item.id).gma")
        try raw.write(to:file,options:.atomic)
        selections.insert(item, for:file)
        return file
    }

    static func unpack(_ data: Data, limit: Int) throws -> Data {
        guard data.count <= limit else { throw SourceWorkshopError.tooLarge }
        if data.starts(with:[0x47,0x4d,0x41,0x44]) { return data }
        let result = try SourceWorkshopLZMA.decode(data,limit:limit)
        guard result.starts(with:[0x47,0x4d,0x41,0x44]) else { throw SourceWorkshopError.invalidArchive }
        return result
    }
}

/// One serial delegate queue per transfer. Check both declared and actual
/// bytes so a chunked response cannot grow the GMA buffer past its budget.
final class WorkshopTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let maximum: Int
    let content: Bool
    private var data = Data()
    private var failure: SourceWorkshopError?
    // Cancellation can run before the operation has registered its continuation.
    private let transferLock = NSLock()
    private var continuation: CheckedContinuation<Data,Error>?
    init(maximum:Int,content:Bool) { self.maximum = maximum; self.content = content }

    func run(_ request: URLRequest) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = content ? 600 : 45
        let session = URLSession(configuration:config,delegate:self,delegateQueue:nil)
        let task = session.dataTask(with:request)
        defer { session.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { reply in
                transferLock.lock()
                if Task.isCancelled {
                    transferLock.unlock()
                    task.cancel()
                    reply.resume(throwing: CancellationError())
                    return
                }
                continuation = reply
                transferLock.unlock()
                task.resume()
            }
        }, onCancel: {
            self.transferLock.lock()
            let started = self.continuation != nil
            self.transferLock.unlock()
            if started { task.cancel() }
        })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard content, let url = request.url, SourceWorkshop.contentURL(url.absoluteString) == url,
              url.scheme == "https" else {
            failure = .network
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,
                    completionHandler:@escaping (URLSession.ResponseDisposition) -> Void) {
        if (response as? HTTPURLResponse)?.statusCode != 200 { failure = .network }
        if response.expectedContentLength > maximum { failure = .tooLarge }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive chunk:Data) {
        guard failure == nil else { return }
        guard chunk.count <= maximum - data.count else {
            failure = .tooLarge
            dataTask.cancel()
            return
        }
        data.append(chunk)
    }

    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        transferLock.lock()
        let reply = continuation
        continuation = nil
        transferLock.unlock()
        if let failure { reply?.resume(throwing:failure) }
        else if let error { reply?.resume(throwing:error) }
        else { reply?.resume(returning:data) }
    }
}
