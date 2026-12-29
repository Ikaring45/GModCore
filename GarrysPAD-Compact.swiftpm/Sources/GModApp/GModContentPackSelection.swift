import Foundation

/// Preserve the original document-picker URLs and their grants. Do not
/// search the ZIP's directory or infer which JSON belongs to a pack.
struct GModContentPackSelection: Equatable, Sendable {
    enum SelectionError: Error, CustomStringConvertible {
        case invalidFiles
        var description: String { "Select one content ZIP and optionally one prop physics JSON file." }
    }

    let archive: URL
    let propManifest: URL?

    init(_ files: [URL]) throws {
        let packs = files.filter { $0.pathExtension.lowercased() == "zip" }
        let manifests = files.filter { $0.pathExtension.lowercased() == "json" }
        guard packs.count == 1, manifests.count <= 1,
              packs.count + manifests.count == files.count else {
            throw SelectionError.invalidFiles
        }
        archive = packs[0]
        propManifest = manifests.first
    }

    static func readManifest(_ url: URL, maximumBytes: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        // One extra byte lets the existing loader report a size violation.
        return try handle.read(upToCount: maximumBytes + 1) ?? Data()
    }
}

// MARK: - Native Files picker and content library

#if canImport(SwiftUI)
import SwiftUI

/// Drawn entirely by the host before the user grants access to any game files.
private struct GModPackIllustration: View {
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 320
            context.translateBy(x: (size.width - 320 * scale) / 2, y: (size.height - 320 * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            func project(_ x: CGFloat, _ y: CGFloat, _ h: CGFloat) -> CGPoint {
                CGPoint(x: 160 + 13 * (x - y), y: 166 + 7 * (x + y) - h)
            }
            func polygon(_ points: [CGPoint]) -> Path {
                var path = Path()
                path.addLines(points)
                path.closeSubpath()
                return path
            }
            func floor(_ z: CGFloat, _ top: [Color], _ edge: Color) {
                let a = project(-5, -5, z), b = project(5, -5, z)
                let c = project(5, 5, z), d = project(-5, 5, z)
                let e = project(5, -5, z - 12), f = project(5, 5, z - 12), g = project(-5, 5, z - 12)
                context.fill(polygon([d, c, f, g]), with: .color(edge))
                context.fill(polygon([b, e, f, c]), with: .color(edge.opacity(0.58)))
                let face = polygon([a, b, c, d])
                context.fill(
                    face, with: .linearGradient(Gradient(colors: top), startPoint: a, endPoint: c))
                context.stroke(face, with: .color(.white.opacity(0.46)), lineWidth: 1.2)
                var grid = Path()
                for i in -4...4 {
                    let u = CGFloat(i)
                    grid.move(to: project(u, -5, z)); grid.addLine(to: project(u, 5, z))
                    grid.move(to: project(-5, u, z)); grid.addLine(to: project(5, u, z))
                }
                context.stroke(grid, with: .color(.white.opacity(0.17)), lineWidth: 0.8)
            }
            let cobalt = Color(red: 0.08, green: 0.32, blue: 0.91)
            let ice = Color(red: 0.51, green: 0.89, blue: 1)
            floor(-48, [cobalt.opacity(0.64), cobalt.opacity(0.34)], cobalt.opacity(0.7))
            floor(-5, [cobalt, .blue], cobalt)
            floor(38, [ice, .blue], Color(red: 0.04, green: 0.42, blue: 1))
            // Raised blocks on the top layer, aligned to the plan grid.
            func block(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ d: CGFloat, _ h: CGFloat) {
                let a = project(x, y, h), b = project(x + w, y, h)
                let c = project(x + w, y + d, h), e = project(x, y + d, h)
                let f = project(x + w, y + d, 38)
                context.fill(polygon([e, c, f, project(x, y + d, 38)]), with: .color(ice))
                context.fill(polygon([b, c, f, project(x + w, y, 38)]), with: .color(cobalt))
                context.fill(polygon([a, b, c, e]), with: .color(.white))
            }
            block(-4, -3, 3, 4, 77)
            block(0, -4, 2, 2, 104)
            block(1, -1, 3, 3, 62)
            block(-2, 2, 2, 2, 55)
            var markers = Path()
            for x: CGFloat in [-5, 5] {
                for y: CGFloat in [-5, 5] {
                    markers.move(to: project(x, y, 42))
                    markers.addLine(to: project(x, y, 93))
                }
            }
            context.stroke(
                markers, with: .color(ice.opacity(0.66)),
                style: StrokeStyle(lineWidth: 1.3, dash: [3, 4]))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private func packBytes(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
}

@MainActor
private struct GModPackProgress: View {
    @ObservedObject var content: GModPlaygroundContentModel
    let language: GModMenuLanguageSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let state = content.verificationState {
                let p = state.progress
                HStack {
                    Text(language.phrase(state.stage.localizationKey))
                    Spacer()
                    Text("\(Int(state.fractionCompleted*100))%")
                        .fontWeight(.semibold)
                }
                ProgressView(value: state.fractionCompleted)
                    .accessibilityLabel(language.phrase(state.stage.localizationKey))
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text("\(p.completedFileCount) / \(p.totalFileCount)")
                        Spacer()
                        Text(packBytes(p.completedByteCount) + " / " + packBytes(p.totalByteCount))
                    }
                    Text(packBytes(p.completedByteCount) + " / " + packBytes(p.totalByteCount))
                }
                .font(.subheadline).foregroundStyle(.secondary)
                if let name = p.currentPath {
                    Text(verbatim: name)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            } else {
                ProgressView(language.phrase("garryspad.content.validating"))
            }
            Button(language.phrase("garryspad.content.cancel-validation")) {
                content.cancelValidation()
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityIdentifier("garryspad.content.cancel-validation")
        }
        .monospacedDigit()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("garryspad.content.verification")
    }
}

@MainActor
struct GModPackLanding: View {
    @ObservedObject var content: GModPlaygroundContentModel
    let language: GModMenuLanguageSnapshot
    let choose: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var expanded = false

    private var error: String? {
        if case let .failed(reason) = content.state { return reason }
        return nil
    }
    private var loading: Bool {
        if case .loading = content.state { return true }
        return false
    }
    private func label(_ key: String) -> String { language.phrase("garryspad.content." + key) }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 800 && !typeSize.isAccessibilitySize
            let layout =
                wide ? AnyLayout(HStackLayout(spacing: 48)) : AnyLayout(VStackLayout(spacing: 12))
            let side = wide ? min(geo.size.width * 0.35, 356) : min(190, max(90, geo.size.height * 0.22))
            ScrollView {
                layout {
                    GModPackIllustration().frame(width: side, height: side)
                    panel.frame(maxWidth: 452, alignment: .leading)
                }
                .frame(maxWidth: .infinity, minHeight: max(0, geo.size.height - 48))
                .padding(24)
            }
            .background {
                ZStack {
                    Color(red: 0.035, green: 0.068, blue: 0.135)
                    RadialGradient(
                        colors: [Color.blue.opacity(0.35), .clear],
                        center: wide ? UnitPoint(x: 0.27, y: 0.48) : .top,
                        startRadius: 0, endRadius: max(geo.size.width, geo.size.height) * 0.5)
                }
                .ignoresSafeArea()
            }
        }
        .foregroundStyle(.white)
        .tint(Color(red: 0.36, green: 0.77, blue: 1))
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 9) {
                Image("GarrysPADMark", bundle: .module)
                    .renderingMode(.original)
                    .resizable()
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                Text("Garry’s PAD").fontWeight(.bold)
            }
            .font(.headline).foregroundStyle(Color(red: 0.53, green: 0.82, blue: 1))
            VStack(alignment: .leading, spacing: 10) {
                Text(label(loading ? "opening-title" : error == nil ? "choose-title" : "failed-title"))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(label(loading ? "opening-detail" : error == nil ? "choose-detail" : "failed-help"))
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.78))
                    .lineSpacing(4)
                    .accessibilityIdentifier("garryspad.content.status")
            }
            if let warning = content.persistenceWarning {
                Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if loading {
                GModPackProgress(content: content, language: language)
            } else {
                Button(action: choose) {
                    Label(label(error == nil ? "choose-action" : "choose-another"), systemImage: "folder")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.03, green: 0.37, blue: 0.86))
                .controlSize(.large)
                .accessibilityIdentifier("garryspad.content.choose")
                if content.hasSavedSelection {
                    Button {
                        content.reloadSavedSelection()
                    } label: {
                        Label(label("reopen"), systemImage: "clock.arrow.circlepath")
                            .frame(maxWidth: .infinity, minHeight: 28)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityIdentifier("garryspad.content.reopen")
                }
                DisclosureGroup(label(error == nil ? "help" : "details"), isExpanded: $expanded) {
                    Text(verbatim: error ?? label("help-detail"))
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.76))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                }
                .font(.subheadline)
                if error != nil && content.hasSavedSelection {
                    Button(label("forget"), role: .destructive) { content.forgetSelection() }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("garryspad.content.forget")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor
struct GModPackLibrary: View {
    @ObservedObject var content: GModPlaygroundContentModel
    @ObservedObject var settings: GModContentSettingsStore
    let language: GModMenuLanguageSnapshot
    let canChooseManifest: Bool
    let choose: () -> Void
    let unmount: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmRemoval = false
    @State private var showDetails = false

    private func label(_ key: String) -> String { language.phrase("garryspad.content." + key) }

    var body: some View {
        NavigationStack {
            Form {
                if let metadata = content.metadata { summary(metadata) }
                if content.isValidatingCandidate {
                    Section {
                        GModPackProgress(content: content, language: language).padding(.vertical, 6)
                    }
                } else {
                    if let failure = content.lastError {
                        Section {
                            Label(label("unchanged"), systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(verbatim: failure).font(.footnote).textSelection(.enabled)
                        }
                    }
                    if let warning = content.persistenceWarning {
                        Section { Text(verbatim: warning).font(.footnote).foregroundStyle(.orange) }
                    }
                    actions
                }
            }
            .navigationTitle(label("title"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(label("done")) { dismiss() }.disabled(content.isValidatingCandidate)
                }
            }
            .interactiveDismissDisabled(content.isValidatingCandidate)
        }
    }

    @ViewBuilder private func summary(_ item: GModContentPackMetadata) -> some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: "doc.zipper")
                    .font(.title).foregroundStyle(.white)
                    .frame(width: 52, height: 60)
                    .background(Color.blue.gradient, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: item.zipFileName)
                        .font(.headline).lineLimit(3).truncationMode(.middle)
                        .accessibilityIdentifier("garryspad.content.active-pack")
                    Text(
                        [item.profile ?? "", packBytes(item.archiveByteCount ?? item.payloadByteCount)]
                            .filter { !$0.isEmpty }.joined(separator: "  ·  ")
                    )
                    .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
            Label(
                label(item.manifestStatus == .fullIntegrityVerified ? "verified-all" : "verified-core"),
                systemImage: "checkmark.circle.fill"
            )
            .foregroundStyle(.green)
            .accessibilityIdentifier("garryspad.content.integrity")
            DisclosureGroup(label("details"), isExpanded: $showDetails) {
                LabeledContent(label("file-count"), value: item.fileCount.formatted())
                LabeledContent(label("mounted-vpks"), value: item.mountedVPKCount.formatted())
                if let date = content.lastValidationDate {
                    LabeledContent(
                        label("last-check"), value: date.formatted(date: .abbreviated, time: .shortened))
                }
                if let file = content.propPhysicsManifestURL {
                    LabeledContent("JSON", value: file.lastPathComponent)
                }
                Text(language.phrase(item.securityScopeStatus.localizationKey)).foregroundStyle(
                    .secondary)
                Text(language.phrase(item.manifestStatus.localizationKey)).foregroundStyle(.secondary)
            }
        } header: {
            Text(label("current"))
        }
    }

    @ViewBuilder private var actions: some View {
        Section {
            Button(action: choose) { Label(label("change"), systemImage: "folder") }
                .accessibilityIdentifier("garryspad.content.change")
            Button {
                content.revalidateActiveSelection()
            } label: {
                Label(label("check-all"), systemImage: "checkmark.shield")
            }
            .accessibilityIdentifier("garryspad.content.revalidate")
        } footer: {
            Text(label(canChooseManifest ? "switch-help" : "switch-only"))
        }
        Section {
            Toggle(
                language.phrase("garryspad.options.auto-reload"),
                isOn: Binding(
                    get: { settings.automaticallyReloadsLastPack },
                    set: { settings.setAutomaticallyReloadsLastPack($0) })
            )
            .accessibilityIdentifier("garryspad.content.autoload")
            Toggle(
                language.phrase("garryspad.options.backgrounds"),
                isOn: Binding(
                    get: { settings.menuBackgroundsEnabled },
                    set: { settings.setMenuBackgroundsEnabled($0) }))
            Toggle(
                language.phrase("garryspad.options.water-copies"),
                isOn: Binding(
                    get: { settings.waterFrameCopies },
                    set: { settings.setWaterFrameCopies($0) }))
            .accessibilityIdentifier("garryspad.content.water-copies")
            Toggle(
                language.phrase("garryspad.options.dx80-studio"),
                isOn: Binding(
                    get: { settings.dx80Studio },
                    set: { settings.setDX80Studio($0) }))
            .accessibilityIdentifier("garryspad.content.dx80-studio")
        }
        Section {
            Button(role: .destructive) {
                confirmRemoval = true
            } label: {
                Label(label("unmount"), systemImage: "eject")
            }
            .accessibilityIdentifier("garryspad.content.unmount")
            .confirmationDialog(
                label("forget-question"), isPresented: $confirmRemoval, titleVisibility: .visible
            ) {
                Button(label("unmount"), role: .destructive, action: unmount)
                Button(language.phrase("garryspad.control.cancel"), role: .cancel) {}
            } message: {
                Text(label("forget-help"))
            }
        }
    }
}
#endif
