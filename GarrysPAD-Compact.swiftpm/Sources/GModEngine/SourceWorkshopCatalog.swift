import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct SourceWorkshopCatalog: Sendable {
    public let items: [SourceWorkshopItem]
    public let unavailableIDs: [UInt64]
    public let collections: [UInt64]
}

extension SourceWorkshop {
    public static func inputIDs(_ input: String) throws -> [UInt64] {
        guard input.utf8.count <= 65_536 else { throw SourceWorkshopError.invalidID }
        var ids = [UInt64](), seen = Set<UInt64>()
        for part in input.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "、" }) {
            let id = try itemID(String(part))
            if seen.insert(id).inserted { ids.append(id) }
        }
        guard !ids.isEmpty, ids.count <= 256 else { throw SourceWorkshopError.invalidID }
        return ids
    }

    private static func query(_ ids: [UInt64], collections: Bool) async throws -> Data {
        let url = collections ? URL(string:"https://api.steampowered.com/ISteamRemoteStorage/GetCollectionDetails/v1/")! : details
        var request = URLRequest(url:url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        let count = collections ? "collectioncount" : "itemcount"
        let fields = ids.enumerated().map { "publishedfileids%5B\($0.offset)%5D=\($0.element)" }
        request.httpBody = Data((["\(count)=\(ids.count)"] + fields).joined(separator:"&").utf8)
        return try await WorkshopTransfer(maximum:8*1024*1024,content:false).run(request)
    }

    public static func catalog(_ input: String) async throws -> SourceWorkshopCatalog {
        try await catalog(ids:inputIDs(input), query: { try await query($0,collections:$1) })
    }

    static func catalog(ids: [UInt64], query: ([UInt64],Bool) async throws -> Data) async throws -> SourceWorkshopCatalog {
        var pending = ids, visited = Set<UInt64>(), groups = [UInt64]()
        var found = [SourceWorkshopItem](), missing = [UInt64]()
        func rows(_ bytes: Data, _ field: String) throws -> [[String:Any]] {
            guard bytes.count <= 8*1024*1024,
                  let top = try? JSONSerialization.jsonObject(with:bytes) as? [String:Any],
                  let body = top["response"] as? [String:Any],
                  let result = body[field] as? [[String:Any]] else { throw SourceWorkshopError.unavailable }
            return result
        }
        func idOf(_ obj: [String:Any]) -> UInt64? {
            uint(obj["publishedfileid"])
        }
        for depth in 0...8 where !pending.isEmpty {
            try Task.checkCancellation()
            let layer = pending.filter { visited.insert($0).inserted }
            pending.removeAll()
            guard visited.count <= 256 else { throw SourceWorkshopError.tooLarge }
            for offset in stride(from:0,to:layer.count,by:32) {
                let batch = Array(layer.dropFirst(offset).prefix(32))
                let details = try rows(try await query(batch,false),"publishedfiledetails")
                var children: [UInt64:[UInt64]] = [:]
                let potentialGroups = batch.filter { id in
                    // GetCollectionDetails does not carry the game's app ID
                    // or visibility. Check both before following child IDs.
                    guard let row = details.first(where:{ idOf($0)==id }),
                          (try? validatePublicItem(row)) != nil else { return false }
                    return hasPreviewAsFile(row) ||
                        ((row["file_url"] as? String ?? "").isEmpty && (uint(row["file_size"]) ?? 0) == 0)
                }
                if !potentialGroups.isEmpty {
                    let collectionRows = try rows(try await query(potentialGroups,true),"collectiondetails")
                    for row in collectionRows {
                        guard let id = idOf(row), potentialGroups.contains(id),
                              uint(row["result"]) == 1,
                              let entries = row["children"] as? [[String:Any]] else { continue }
                        guard entries.count <= 256 else { throw SourceWorkshopError.tooLarge }
                        children[id] = entries.compactMap(idOf)
                    }
                }
                for id in batch {
                    if let list = children[id] {
                        groups.append(id)
                        pending += list.filter { !visited.contains($0) }
                        guard pending.count <= 4096, depth < 8 || pending.isEmpty else { throw SourceWorkshopError.tooLarge }
                        continue
                    }
                    guard let row = details.first(where:{ idOf($0)==id }) else { missing.append(id); continue }
                    let single = try JSONSerialization.data(withJSONObject:["response":["publishedfiledetails":[row]]])
                    do { found.append(try decodeDetails(single,id:id)) }
                    catch {
                        if ids.count == 1 && groups.isEmpty { throw error }
                        missing.append(id)
                    }
                }
            }
        }
        return SourceWorkshopCatalog(items:found,unavailableIDs:missing,collections:groups)
    }
}
