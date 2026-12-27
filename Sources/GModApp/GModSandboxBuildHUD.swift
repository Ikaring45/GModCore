import SwiftUI
import GModEngine

enum GModSandboxMenu: Equatable {
    case closed, aim, props, tools
}

/// The upper right belongs to Q, C and pause. The bottom bar sits between
/// the two touch surfaces, moving above them in a narrow split view.
struct GModSandboxLayout {
    let top, leading, trailing, bottom, width, height: CGFloat
    let headerWidth, barWidth, barLeading, barTrailing, barBottom: CGFloat
    let compact, compactActions, moveActionsToTop: Bool
    let roomBelowAim: CGFloat

    init(size: CGSize, overlay: GModInGameOverlayLayout) {
        top = CGFloat(overlay.topInset)
        leading = CGFloat(overlay.leadingInset)
        trailing = CGFloat(overlay.trailingInset)
        bottom = CGFloat(overlay.bottomInset)
        width = max(1, size.width - leading - trailing)
        height = max(1, size.height - top - bottom)
        headerWidth = max(1, width - CGFloat(3 * overlay.utilityButtonSize + 4 * overlay.utilitySpacing))
        let stick = CGFloat(overlay.joystickDiameter)
        let look = CGFloat(overlay.lookPadWidth)
        let stacked = width - stick - look < 320
        barLeading = leading + (stacked ? 0 : stick + 12)
        barTrailing = trailing + (stacked ? 0 : look + 12)
        barBottom = bottom + (stacked ? max(stick, CGFloat(overlay.lookPadHeight)) + 10 : 0)
        barWidth = min(420, max(1, size.width - barLeading - barTrailing))
        roomBelowAim = size.height * 0.5 - barBottom
        compactActions = roomBelowAim < 136
        moveActionsToTop = roomBelowAim < 84
        compact = height < (stacked ? 480 : 360)
    }
}

enum GModSandboxStyle {
    static let ink = Color(red: 0.04, green: 0.09, blue: 0.13)
    static let mint = Color(red: 0.40, green: 0.94, blue: 0.84)
    static let amber = Color(red: 1, green: 0.78, blue: 0.36)
    static let coral = Color(red: 1, green: 0.47, blue: 0.42)
}

private extension View {
    func sandboxSurface() -> some View {
        foregroundColor(.white)
            .background(GModSandboxStyle.ink.opacity(0.93), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(0.19)).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.24), radius: 5, y: 2)
    }
}

private struct SandboxButton: ButtonStyle {
    var emphasis: Color?
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44)
            .foregroundColor(emphasis == nil ? .white : GModSandboxStyle.ink)
            .background(emphasis ?? Color.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.39)
    }
}

struct GModSandboxBuildHUD: View {
    let frame: SourceSandboxFrame
    let layout: GModSandboxLayout
    let japanese: Bool
    @Binding var menu: GModSandboxMenu
    let execute: (String) -> Void
    @State private var confirmingCleanup = false
    @State private var confirmingOverwrite = false

    private typealias Paint = GModSandboxStyle
    private var holding: Bool { frame.heldID != nil }
    private var linking: Bool { frame.tool != .grab && frame.tool != .remove }
    private var target: SourceSandboxProp? {
        guard let id = frame.heldID ?? frame.aimedID else { return nil }
        return frame.props.first { $0.id == id }
    }
    private var atLimit: Bool { frame.props.count >= frame.limit }
    private var needsSecond: Bool { linking && frame.anchorID != nil }
    private var validTarget: Bool {
        target != nil && (!needsSecond || target?.id != frame.anchorID)
    }
    private var tint: Color {
        if frame.tool == .remove { return Paint.coral }
        if holding { return Paint.amber }
        return validTarget ? Paint.mint : .white
    }
    private var hasTray: Bool { menu == .props || menu == .tools }
    private var fullHeader: Bool { layout.headerWidth >= 304 }
    private var showTabTitles: Bool { layout.headerWidth >= 430 }
    private var hasRoomForCaption: Bool {
        let actionHeight: CGFloat = holding && !layout.compactActions ? 106 : 56
        return layout.moveActionsToTop ? layout.roomBelowAim >= 60 :
            layout.roomBelowAim >= actionHeight + 84
    }

    var body: some View {
        ZStack {
            reticle
            VStack(alignment: .leading, spacing: layout.compact ? 2 : 7) {
                header
                if hasTray {
                    tray
                } else if layout.moveActionsToTop {
                    actions.frame(width: layout.barWidth)
                }
            }
            .padding(.top, layout.top)
            .padding(.leading, layout.leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if !layout.moveActionsToTop {
                actions
                    .frame(width: layout.barWidth)
                    .padding(.leading, layout.barLeading)
                    .padding(.trailing, layout.barTrailing)
                    .padding(.bottom, layout.barBottom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.78)
    }

    private var header: some View {
        HStack(spacing: 4) {
            Button {
                if holding || frame.anchorID != nil || frame.tool != .grab { execute("pad_cancel") }
                menu = .closed
            } label: { Image(systemName: "xmark") }
                .accessibilityLabel(Text(japanese ? "組み立てを終了" : "Exit build mode"))
                .accessibilityIdentifier("garryspad.sandbox.close")
            if layout.headerWidth < 150 {
                Button { menu = hasTray ? .aim : .props } label: {
                    Image(systemName: "square.grid.2x2.fill")
                }
                .buttonStyle(SandboxButton(emphasis: hasTray ? Paint.mint : nil))
                .accessibilityLabel(Text(japanese ? "パーツと工具" : "Parts and tools"))
            } else {
                tab(.props, "cube.fill", (japanese ? "パーツ " : "Parts ") + "\(frame.props.count)/\(frame.limit)")
                tab(.tools, frame.tool.icon, japanese ? "工具" : "Tools")
            }
            if fullHeader { maintenance }
        }
        .padding(4)
        .buttonStyle(SandboxButton())
        .sandboxSurface()
    }

    private func tab(_ page: GModSandboxMenu, _ icon: String, _ title: String) -> some View {
        Button { menu = menu == page ? .aim : page } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                if showTabTitles {
                    Text(title).monospacedDigit()
                }
            }
            .padding(.horizontal, showTabTitles ? 10 : 0)
        }
        .buttonStyle(SandboxButton(emphasis: menu == page ? Paint.mint : nil))
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(page == .props ? "garryspad.sandbox.props" : "garryspad.sandbox.tools")
    }

    @ViewBuilder private var maintenance: some View {
        Button { execute("pad_undo") } label: { Image(systemName: "arrow.uturn.backward") }
            .disabled(!frame.canUndo)
            .accessibilityLabel(Text(japanese ? "元に戻す" : "Undo build action"))
            .accessibilityIdentifier("garryspad.sandbox.undo")
        blueprintMenu
        Button { confirmingCleanup = true } label: {
            Image(systemName: "trash").foregroundColor(Paint.coral)
        }
        .disabled(frame.props.isEmpty)
        .accessibilityLabel(Text(japanese ? "すべて片付ける" : "Clear all parts"))
        .accessibilityIdentifier("garryspad.sandbox.cleanup")
        .confirmationDialog(japanese ? "パーツと接続をすべて削除しますか？" : "Remove all parts and connections?",
                            isPresented: $confirmingCleanup, titleVisibility: .visible) {
            Button(japanese ? "すべて削除" : "Remove all", role: .destructive) {
                execute("pad_cleanup")
                menu = .props
            }
            Button(japanese ? "キャンセル" : "Cancel", role: .cancel) {}
        }
    }

    private var restoreTitle: String {
        if !frame.hasBlueprint { return SourceSandboxStatus.emptySlot.message(japanese) }
        if !frame.props.isEmpty { return SourceSandboxStatus.clearFirst.message(japanese) }
        return japanese ? "保存した作品を復元" : "Restore saved build"
    }

    private func saveBuild() {
        guard !frame.props.isEmpty else { return }
        menu = .aim
        execute("pad_save")
    }

    private var blueprintMenu: some View {
        Menu {
            Button {
                if frame.hasBlueprint { confirmingOverwrite = true }
                else { saveBuild() }
            } label: {
                Label(japanese ? "このマップの作品を保存" : "Save build for this map",
                      systemImage: "square.and.arrow.down")
            }
            .disabled(frame.props.isEmpty)
            .accessibilityIdentifier("garryspad.sandbox.pad_save")
            Button {
                menu = .aim
                execute("pad_load")
            } label: {
                Label(restoreTitle, systemImage: "square.and.arrow.up")
            }
            .disabled(!frame.hasBlueprint || !frame.props.isEmpty)
            .accessibilityIdentifier("garryspad.sandbox.pad_load")
        } label: {
            Image(systemName: frame.hasBlueprint ? "folder.fill" : "folder")
                .foregroundColor(frame.hasBlueprint ? Paint.mint : .white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("garryspad.sandbox.blueprint")
        .accessibilityLabel(Text(japanese ? "作品の保存と復元" : "Save or restore build"))
        .confirmationDialog(japanese ? "このマップの作品を上書きしますか？" : "Replace this map’s saved build?",
                            isPresented: $confirmingOverwrite, titleVisibility: .visible) {
            Button(japanese ? "上書き保存" : "Replace", role: .destructive) { saveBuild() }
            Button(japanese ? "キャンセル" : "Cancel", role: .cancel) {}
        } message: {
            Text(japanese ? "保存できる作品はマップごとに1つです。以前の作品は復元できなくなります。"
                          : "Each map has one slot. You won’t be able to restore the previous build.")
        }
    }

    private var tray: some View {
        let parts = menu == .props
        let count = parts ? SourceSandboxKind.allCases.count + 2 : SourceSandboxTool.allCases.count
        let extra: CGFloat = (fullHeader ? 0 : 144) + (layout.headerWidth < 150 ? 48 : 0)
        let fit = ((layout.width - extra - 4) / CGFloat(count)).rounded(.down) - 4
        let cell = parts ? min(90, max(74, fit)) : min(76, max(68, fit))
        let needed = CGFloat(count) * (cell + 4) + extra
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                if layout.headerWidth < 150 {
                    tab(parts ? .tools : .props, parts ? "wrench.fill" : "cube.fill",
                        parts ? (japanese ? "工具" : "Tools") : (japanese ? "パーツ" : "Parts"))
                }
                if !fullHeader { maintenance }
                if parts {
                    starter(domino: false, width: cell)
                    starter(domino: true, width: cell)
                    ForEach(SourceSandboxKind.allCases, id: \.rawValue) { kind in
                        Button {
                            menu = .aim
                            execute("pad_spawn " + kind.rawValue)
                        } label: {
                            VStack(spacing: 3) {
                                GModSandboxPartIcon(kind: kind)
                                    .frame(width: 68, height: layout.compact ? 23 : 40)
                                Text(kind.title(japanese)).font(.system(size: 12, weight: .bold))
                            }
                            .frame(width: cell, height: layout.compact ? 44 : 68)
                        }
                        .disabled(atLimit)
                        .accessibilityIdentifier("garryspad.sandbox.spawn." + kind.rawValue)
                    }
                } else {
                    ForEach(SourceSandboxTool.allCases, id: \.rawValue) { tool in
                        Button {
                            menu = .aim
                            execute("pad_tool " + tool.rawValue)
                        } label: {
                            VStack(spacing: 6) {
                                Image(systemName: tool.icon).font(.system(size: 19, weight: .medium))
                                Text(tool.title(japanese)).font(.system(size: 12, weight: .bold))
                            }
                            .frame(width: cell, height: layout.compact ? 44 : 62)
                        }
                        .buttonStyle(SandboxButton(emphasis: frame.tool == tool ? Paint.mint : nil))
                        .accessibilityIdentifier("garryspad.sandbox.tool." + tool.rawValue)
                    }
                }
            }
            .buttonStyle(SandboxButton())
        }
        .frame(width: min(max(1, layout.width - 8), needed - 4),
               height: layout.compact ? 44 : (parts ? 68 : 62))
        .padding(4)
        .sandboxSurface()
    }

    private func starter(domino: Bool, width: CGFloat) -> some View {
        let required = domino ? 6 : 3
        let name = domino ? (japanese ? "ドミノ" : "Dominoes") : (japanese ? "3段積み" : "Tower")
        let detail = domino ? (japanese ? "6枚・自動" : "6 · Auto tip") : (japanese ? "木箱 × 3" : "3 crates")
        let command = domino ? "pad_scene domino" : "pad_scene stack"
        return Button {
            menu = .aim
            execute(command)
        } label: {
            VStack(spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: "play.fill").font(.system(size: 10))
                    if domino {
                        HStack(spacing: 2) {
                            ForEach(0..<6, id: \.self) { index in
                                RoundedRectangle(cornerRadius: 1)
                                    .frame(width: 3, height: 17)
                                    .rotationEffect(.degrees(index == 0 ? 32 : 0), anchor: .bottom)
                            }
                        }
                    } else {
                        VStack(spacing: 1.5) {
                            ForEach(0..<3, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 1).frame(width: 16, height: 5)
                            }
                        }
                    }
                }
                .foregroundColor(Paint.amber)
                Text(name).font(.system(size: 12, weight: .bold))
                if !layout.compact {
                    Text(detail).font(.system(size: 11)).foregroundColor(.white.opacity(0.8))
                }
            }
            .frame(width: width, height: layout.compact ? 44 : 68)
            .background(Paint.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
        }
        .disabled(frame.props.count + required > frame.limit)
        .accessibilityLabel(Text(name + " · " + detail))
        .accessibilityIdentifier(domino ? "garryspad.sandbox.scene.domino" : "garryspad.sandbox.scene.stack")
    }

    private var reticle: some View {
        ZStack {
            ForEach(0..<4, id: \.self) { n in
                Capsule().fill(tint).frame(width: 2.5, height: 7)
                    .offset(y: validTarget ? -11 : -14)
                    .rotationEffect(.degrees(Double(n) * 90))
            }
            Circle().fill(tint).frame(width: 4, height: 4)
        }
        .shadow(color: .black, radius: 1)
        .frame(width: 36, height: 36)
        .overlay(alignment: .top) {
            if hasRoomForCaption && (!layout.compact || !hasTray) {
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: frame.tool.icon).foregroundColor(tint)
                        Text(frame.tool.title(japanese))
                        if let anchor = frame.anchorID {
                            Text("A #\(anchor)  →  B").foregroundColor(Paint.mint)
                        }
                        if let target {
                            Text(target.kind.title(japanese) + " #\(target.id)").foregroundColor(tint)
                            if target.frozen { Image(systemName: "snowflake") }
                        }
                    }
                    if !layout.compact {
                        Text(frame.status == .ready ? hint : frame.status.message(japanese))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.white.opacity(0.88))
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .sandboxSurface()
                .fixedSize()
                .offset(y: 43)
            }
        }
        .allowsHitTesting(false)
    }

    private var hint: String {
        if holding { return japanese ? "視点で移動・固定で設置" : "Move with look · Freeze to place" }
        if frame.props.isEmpty && frame.hasBlueprint {
            return japanese ? "フォルダから作品を復元できます" : "Open the folder to restore your build"
        }
        if frame.props.isEmpty { return japanese ? "パーツを選んで配置" : "Choose a part to begin" }
        if needsSecond { return japanese ? "別のパーツを狙って接続" : "Aim at another part to connect" }
        if linking { return japanese ? "最初の接続点を狙う" : "Aim at the first attachment point" }
        return japanese ? "照準をパーツに合わせる" : "Aim the crosshair at a part"
    }

    private var actions: some View {
        VStack(spacing: 4) {
            if holding && !layout.compactActions {
                HStack(spacing: 4) {
                    action("minus", japanese ? "手前" : "Near", "pad_distance -24")
                    action("plus", japanese ? "奥" : "Far", "pad_distance +24")
                    action("arrow.triangle.2.circlepath", japanese ? "左右" : "Yaw", "pad_rotate yaw")
                    action("arrow.up.and.down", japanese ? "上下" : "Pitch", "pad_rotate pitch")
                    action("rotate.right", japanese ? "傾き" : "Roll", "pad_rotate roll")
                }
            }
            HStack(spacing: 4) {
                if frame.props.isEmpty {
                    Button { menu = .props } label: {
                        Label(japanese ? "パーツを追加" : "Add a part", systemImage: "plus")
                            .frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .buttonStyle(SandboxButton(emphasis: Paint.mint))
                } else {
                    action(frame.tool.icon, primaryTitle, "pad_action",
                           emphasis: frame.tool == .remove ? Paint.coral : Paint.mint)
                        .disabled(!validTarget)
                    if !linking && frame.tool != .remove {
                        let frozen = target?.frozen == true
                        action(frozen ? "lock.open.fill" : "lock.fill",
                               frozen ? (japanese ? "解除" : "Unfreeze") : (japanese ? "固定" : "Freeze"),
                               "pad_freeze").disabled(target == nil)
                        action("plus.square.on.square", japanese ? "複製" : "Copy", "pad_duplicate")
                            .disabled(target == nil || atLimit)
                        if holding {
                            action("paperplane.fill", japanese ? "投げる" : "Throw", "pad_throw", emphasis: Paint.amber)
                            if layout.compactActions {
                                Menu {
                                    Button(japanese ? "手前に移動" : "Bring closer") { execute("pad_distance -24") }
                                    Button(japanese ? "奥に移動" : "Move farther") { execute("pad_distance +24") }
                                    Button(japanese ? "左右に回転" : "Yaw") { execute("pad_rotate yaw") }
                                    Button(japanese ? "上下に回転" : "Pitch") { execute("pad_rotate pitch") }
                                    Button(japanese ? "傾ける" : "Roll") { execute("pad_rotate roll") }
                                } label: {
                                    Image(systemName: "move.3d")
                                        .frame(width: 44, height: 46)
                                }
                                .accessibilityLabel(Text(japanese ? "位置と角度" : "Position and angle"))
                            }
                        }
                    } else {
                        action("xmark", japanese ? "取消" : "Cancel", "pad_cancel")
                    }
                    if !fullHeader && !hasTray && !(holding && layout.compactActions) {
                        action("arrow.uturn.backward", japanese ? "戻す" : "Undo", "pad_undo")
                            .disabled(!frame.canUndo)
                    }
                }
            }
        }
        .padding(layout.moveActionsToTop ? 3 : 5)
        .sandboxSurface()
    }

    private var primaryTitle: String {
        if frame.tool == .remove { return japanese ? "削除" : "Remove" }
        if linking {
            if needsSecond { return japanese ? "Bを接続" : "Connect B" }
            return japanese ? "Aを選択" : "Pick A"
        }
        return holding ? (japanese ? "離す" : "Drop") : (japanese ? "つかむ" : "Grab")
    }

    private func action(_ icon: String, _ title: String, _ command: String,
                        emphasis: Color? = nil) -> some View {
        Button {
            menu = .aim
            execute(command)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .bold))
            }
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 46)
        }
        .buttonStyle(SandboxButton(emphasis: emphasis))
        .accessibilityIdentifier("garryspad.sandbox." + command)
    }
}

private extension SourceSandboxTool {
    var icon: String {
        switch self {
        case .grab: return "hand.raised.fill"
        case .weld: return "link"
        case .rope: return "point.topleft.down.curvedto.point.bottomright.up"
        case .axis: return "rotate.3d"
        case .socket: return "circle.circle.fill"
        case .slider: return "arrow.left.and.right"
        case .advanced: return "move.3d"
        case .pulley: return "arrow.up.arrow.down"
        case .remove: return "trash"
        }
    }

    func title(_ ja: Bool) -> String {
        switch self {
        case .grab: return ja ? "つかむ" : "Grab"
        case .weld: return ja ? "溶接" : "Weld"
        case .rope: return ja ? "ロープ" : "Rope"
        case .axis: return ja ? "回転軸" : "Axis"
        case .socket: return ja ? "球関節" : "Socket"
        case .slider: return ja ? "スライド" : "Slider"
        case .advanced: return ja ? "角度制限" : "Adv. joint"
        case .pulley: return ja ? "滑車" : "Pulley"
        case .remove: return ja ? "削除" : "Remove"
        }
    }
}

private extension SourceSandboxKind {
    func title(_ ja: Bool) -> String {
        switch self {
        case .crate: return ja ? "木箱" : "Crate"
        case .plank: return ja ? "板" : "Plank"
        case .beam: return ja ? "鉄骨" : "Beam"
        case .panel: return ja ? "パネル" : "Panel"
        case .block: return ja ? "ブロック" : "Block"
        case .drum: return ja ? "ドラム缶" : "Drum"
        }
    }
}

private extension SourceSandboxStatus {
    func message(_ ja: Bool) -> String {
        switch self {
        case .ready: return ja ? "パーツを選択" : "Choose a part"
        case .spawned: return ja ? "追加しました" : "Part added"
        case .grabbed: return ja ? "視点で移動できます" : "Move with look"
        case .released: return ja ? "離しました" : "Released"
        case .frozen: return ja ? "固定しました" : "Frozen"
        case .unfrozen: return ja ? "固定を解除しました" : "Unfrozen"
        case .thrown: return ja ? "投げました" : "Thrown"
        case .anchorSet: return ja ? "Aを選択・次はB" : "A selected · Pick B"
        case .linked: return ja ? "接続しました" : "Connected"
        case .removed: return ja ? "削除しました" : "Removed"
        case .cleared: return ja ? "片付けました" : "Cleared"
        case .undone: return ja ? "元に戻しました" : "Undone"
        case .cancelled: return ja ? "つかむモード" : "Grab mode"
        case .blocked: return ja ? "空いている場所を狙ってください" : "Aim at an open space"
        case .limitReached: return ja ? "パーツ数の上限です" : "Part limit reached"
        case .aimAtProp: return ja ? "パーツを狙ってください" : "Aim at a part"
        case .chooseOther: return ja ? "別のパーツを選んでください" : "Choose a different part"
        case .nothingToUndo: return ja ? "元に戻せる操作がありません" : "Nothing to undo"
        case .unavailable: return ja ? "この操作は使えません" : "Action unavailable"
        case .rotated: return ja ? "15° 回転しました" : "Rotated 15°"
        case .saved: return ja ? "作品を保存しました" : "Build saved"
        case .restored: return ja ? "作品を復元しました" : "Build restored"
        case .clearFirst: return ja ? "復元するには先にすべて片付けてください" : "Clear all parts first to restore"
        case .emptySlot: return ja ? "このマップに保存した作品はありません" : "No saved build for this map"
        }
    }
}
