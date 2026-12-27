import Foundation
import SwiftUI
import GModEngine

/// Local Source physics tools. The existing touch joystick drives the car.
struct GModSourceDynamicsControls: View {
    let frame: SourceDynamicsFrame
    let driving: Bool
    let japanese: Bool
    let availableWidth: CGFloat
    let onBuild: () -> Void
    let execute: (String) -> Void
    @State private var expanded: Bool

    init(frame: SourceDynamicsFrame, driving: Bool, japanese: Bool, open: Bool,
         availableWidth: CGFloat, onBuild: @escaping () -> Void,
         execute: @escaping (String) -> Void) {
        self.frame = frame
        self.driving = driving
        self.japanese = japanese
        self.availableWidth = availableWidth
        self.onBuild = onBuild
        self.execute = execute
        _expanded = State(initialValue: open)
    }

    var body: some View {
        HStack(spacing: 8) {
            if frame.sandbox.enabled && !driving {
                Button(action: onBuild) {
                    HStack(spacing: 7) {
                        Image(systemName: "hammer.fill")
                        if availableWidth >= 175 {
                            Text(japanese ? "組み立て" : "Build").lineLimit(1)
                        }
                    }
                    .font(.system(size: 14, weight: .bold))
                    .frame(minWidth: 44, minHeight: 46)
                    .padding(.horizontal, availableWidth >= 175 ? 10 : 0)
                    .foregroundColor(GModSandboxStyle.ink)
                    .background(GModSandboxStyle.mint, in: RoundedRectangle(cornerRadius: 11))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(japanese ? "組み立てメニュー" : "Open build menu"))
                .accessibilityIdentifier("garryspad.sandbox.open")
            }
            ViewThatFits(in: .horizontal) {
                physicsBar.fixedSize(horizontal: true, vertical: false)
                ScrollView(.horizontal, showsIndicators: false) {
                    physicsBar
                }
                .frame(height: 46)
            }
            .layoutPriority(-1)
        }
        .frame(width: availableWidth, alignment: .leading)
    }

    private var physicsBar: some View {
        HStack(spacing: 4) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: expanded ? "chevron.left" : "chevron.right")
                    if availableWidth >= 200 {
                        Text(japanese ? "物理" : "Physics").bold()
                    }
                }
                .padding(.horizontal, 9)
                .frame(minWidth: 44, minHeight: 46)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(japanese ? "物理" : "Physics"))
            .accessibilityIdentifier("garryspad.ivp.toggle")
            if expanded {
                action(frame.flashlight == nil ? "flashlight.off.fill" : "flashlight.on.fill",
                       japanese ? "ライト" : "Light", "pad_flashlight")
                    .foregroundColor(frame.flashlight == nil ? .white : .yellow)
                    .accessibilityValue(frame.flashlight == nil ? "OFF" : "ON")
                action("light.max", japanese ? "照明を置く" : "Place", "pad_projector add")
                    .disabled(frame.activeProjectors.count >= SourceFlashlight.maximumLights)
                if !frame.projectors.isEmpty {
                    action("light.min", japanese ? "照明解除" : "Remove", "pad_projector clear")
                }
                action("car.fill", japanese ? "車両" : "Car", "pad_vehicle")
                action("figure.stand", japanese ? "ラグドール" : "Ragdoll", "pad_ragdoll")
                if !frame.wheels.isEmpty {
                    action(driving ? "figure.walk" : "steeringwheel",
                           driving ? (japanese ? "戻る" : "Exit") : (japanese ? "運転" : "Drive"),
                           driving ? "pad_pilot 0" : "pad_pilot 1")
                }
                if driving {
                    action("camera.rotate", japanese ? "視点" : "View", "pad_camera")
                }
                if !frame.pieces.isEmpty {
                    action("trash", japanese ? "消去" : "Clear", "pad_clear")
                }
            }
            if driving {
                let v = frame.velocity
                VStack(spacing: 2) {
                    Text(verbatim: String(format: "D%d   %.0f km/h", frame.gear, (v.x*v.x+v.y*v.y).squareRoot() * 0.09144))
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                    Text(japanese ? "ジャンプで制動" : "Jump to brake")
                        .font(.caption2)
                }
                .lineLimit(1)
                .padding(.horizontal, 6)
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundColor(.white)
        .buttonStyle(.plain)
        .background(Color.black.opacity(0.74), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.25)))
    }

    private func action(_ icon: String, _ label: String, _ command: String) -> some View {
        Button { execute(command) } label: {
            VStack(spacing: 2) {
                Image(systemName: icon)
                Text(label).font(.caption2)
            }
            .frame(minWidth: 48, minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("garryspad.ivp." + command)
    }
}
