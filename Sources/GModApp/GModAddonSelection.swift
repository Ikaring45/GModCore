import Combine
import Foundation
import GModEngine
import GModGameAssets
import GModGameSession

/// Inspect only the user's selection, without launching a realm or running Lua.
/// Keep a small summary, never a second copy of the mounted archives.
struct GModAddonPreview: Sendable {
    let url: URL
    let titles: [String]
    let models: Int
    let maps: [GModAddonMapName]
    let oversizedMaps: [GModAddonMapName]
    let skipped: [String]

    init(url: URL, mounts: GMLuaAddonMounts) {
        self.url = url
        titles = mounts.addons.map { String(($0.title.isEmpty ? $0.file : $0.title).prefix(120)) }
        models = mounts.addons.reduce(0) { $0 + $1.models }
        var available = [GModAddonMapName](), oversized = [GModAddonMapName]()
        let cap = GModMapAllocationPolicy.iPadValidated.maximumBSPEncodedByteCount
        let entries = (try? mounts.listDirectory(at: "maps")) ?? []
        for entry in entries where !entry.isDirectory && entry.name.lowercased().hasSuffix(".bsp") {
            guard let map = GModAddonMapName(String(entry.name.dropLast(4))) else { continue }
            // A zero-byte budget queries the archive entry or loose file size
            // before any BSP allocation. The session validates again on launch.
            do {
                _ = try mounts.readSelectedBSP(named: map.value, maximumBytes: 0)
            } catch let GMLuaAddonError.exceeded(bytes) {
                if bytes >= SourceBSP.headerByteCount {
                    if UInt64(bytes) > cap { oversized.append(map) }
                    else { available.append(map) }
                }
            } catch { continue }
        }
        maps = available
        oversizedMaps = oversized
        skipped = mounts.skipped.map { String($0.prefix(120)) }
    }
}

enum GModAddonNotice: Equatable {
    case unsupported, unreadable, damaged, tooLarge, notSaved, startFailed

    init(_ error: Error) {
        switch error {
        case GMLuaAddonError.invalidSelection: self = .unsupported
        case GMLuaAddonError.exceeded, GMLuaGMAArchive.Failure.limit, SourceWorkshopError.tooLarge,
             GarrysPADContentPackError.entryTooLarge: self = .tooLarge
        case is GarrysPADContentPackError, is GMLuaGMAArchive.Failure, SourceWorkshopError.invalidArchive:
            self = .damaged
        default: self = .unreadable
        }
    }

    func message(japanese ja: Bool) -> String {
        switch self {
        case .unsupported:
            return ja ? "対応するアドオンが見つかりません。lua や models などが入ったフォルダまたはアーカイブを選んでください。"
                : "No supported add-ons found. Choose a folder or archive containing lua, models or another add-on directory."
        case .unreadable:
            return ja ? "選択した場所を開けません。「ファイル」でダウンロードを確認して選び直してください。"
                : "Cannot open this selection. Check that it is downloaded in Files, then select it again."
        case .damaged:
            return ja ? "アーカイブが破損しているか、形式に対応していません。展開済みフォルダでも試せます。"
                : "Damaged or unsupported archive. You can also choose an unpacked add-on folder."
        case .tooLarge:
            return ja ? "アドオンの容量またはファイル数が上限を超えました。対象を減らしてください。"
                : "The add-on size or file count exceeds the limit. Select a smaller set."
        case .notSaved:
            return ja ? "今回は使用できますが、場所を保存できません。次回は選び直してください。"
                : "Available for this session. The location could not be saved, so select it again next time."
        case .startFailed:
            return ja ? "マップの開始に失敗したため、次の起動ではアドオンをオフにしました。"
                : "The map failed to start. Add-ons have been turned off for the next launch."
        }
    }
}

@MainActor
final class GModAddonSelection: ObservableObject {
    static let bookmarkKey = "GarrysPAD.Addons.SecurityScopedBookmark.v1"
    private let defaults: UserDefaults
    @Published private(set) var enabled = false
    @Published private(set) var preview: GModAddonPreview?
    @Published private(set) var workshop: GModWorkshopSelection?
    @Published private(set) var notice: GModAddonNotice?
    @Published private(set) var check: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var hasBookmark: Bool { defaults.data(forKey: Self.bookmarkKey) != nil }
    // A failed or cancelled restore must not silently switch the user to
    // pack-only add-ons. Clearing the saved selection opts into that mode.
    var canEnable: Bool { check == nil && (preview != nil || !hasBookmark) }
    var launchURL: URL? { enabled ? preview?.url : nil }
    var launchWorkshop: GModWorkshopSelection? { enabled ? workshop : nil }

    func setEnabled(_ value: Bool) {
        enabled = value && canEnable
        if notice == .startFailed { notice = nil }
    }

    func startFailed() {
        guard enabled else { return }
        enabled = false
        notice = .startFailed
    }

    func clear() {
        cancel()
        enabled = false
        preview = nil
        workshop = nil
        defaults.removeObject(forKey: Self.bookmarkKey)
        notice = nil
    }

    func cancel() {
        check?.cancel()
        check = nil
    }

    func receive(_ result: Result<URL, Error>) {
        switch result {
        case let .success(url): select(url)
        case let .failure(error):
            guard (error as? CocoaError)?.code != .userCancelled else { return }
            notice = .unreadable
        }
    }

    /// Only open a previously chosen folder when the add-on sheet is visible.
    /// Persisting a location never persists consent to execute its scripts.
    func restoreIfNeeded() {
        guard preview == nil, check == nil, !enabled,
              let bookmark = defaults.data(forKey: Self.bookmarkKey) else { return }
        inspect(source: .saved(bookmark), download: nil)
    }

    func select(_ url: URL, download: GModWorkshopSelection? = nil) {
        inspect(source: .picked(url), download: download)
    }

    private enum Source: Sendable {
        case picked(URL)
        case saved(Data)
    }

    private func inspect(source: Source, download: GModWorkshopSelection?) {
        cancel()
        enabled = false
        notice = nil
        check = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) { () throws -> (GModAddonPreview, Data?) in
                try Task.checkCancellation()
                let url: URL
                var bookmark: Data?
                switch source {
                case let .picked(picked): url = picked
                case let .saved(data):
                    #if canImport(Darwin)
                    let saved = try GModContentPackBookmarkStore.resolve(data)
                    url = saved.url
                    if !saved.isStale { bookmark = data }
                    #else
                    throw CocoaError(.fileReadUnsupportedScheme)
                    #endif
                }
                guard url.isFileURL else { throw GMLuaAddonError.invalidSelection(url.lastPathComponent) }
                let mounts = try GModWorkshopImport.mountAddons(selectedURL: url)
                try Task.checkCancellation()
                #if canImport(Darwin)
                if download == nil, bookmark == nil {
                    // The selected URL retains its original picker metadata.
                    // Keep the mount's security scope through bookmark creation.
                    bookmark = withExtendedLifetime(mounts) {
                        try? GModContentPackBookmarkStore.makeBookmark(url: url)
                    }
                }
                #endif
                return (GModAddonPreview(url: url, mounts: mounts), bookmark)
            }
            let outcome = await withTaskCancellationHandler {
                await work.result
            } onCancel: {
                work.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            check = nil
            switch outcome {
            case let .success((preview, bookmark)):
                self.preview = preview
                workshop = download
                // A workshop import is pinned by its selection object and can
                // be evicted by the cache after release. Never bookmark it.
                if let bookmark {
                    defaults.set(bookmark, forKey: Self.bookmarkKey)
                } else {
                    defaults.removeObject(forKey: Self.bookmarkKey)
                    if download == nil { notice = .notSaved }
                }
            case let .failure(error):
                // A failed replacement must not destroy a working selection.
                notice = GModAddonNotice(error)
            }
        }
    }
}
