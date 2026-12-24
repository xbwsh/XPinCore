import AppKit
import SwiftUI

private typealias CoreState<T> = SwiftUI.State<T>

public enum XPinAppearance: String, CaseIterable, Identifiable {
    public var id: Self { self }
    case system, light, dark

    public var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色模式"
        case .dark: return "深色模式"
        }
    }

    public var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }

    @MainActor public func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

// 与 XPinPerfTest 共用的明暗色值，弹窗也按当前外观解析。
public enum XPin {
    private static func pair(_ day: Int, _ night: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { mode in
            let hex = mode.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? night : day
            func channel(_ shift: Int) -> CGFloat { CGFloat((hex >> shift) & 255) / 255 }
            return NSColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
        })
    }

    public static let background = pair(0xF5F7FA, 0x0D1116)
    public static let surface = pair(0xFFFFFF, 0x171D24)
    public static let rail = pair(0xEDF1F5, 0x13171D)
    public static let brand = Bundle.main.object(forInfoDictionaryKey: "XPinBrandColor") as? String == "blue"
        ? pair(0x1565CE, 0x73BAFF) : pair(0x008F78, 0x52DEBF)
    public static let muted = pair(0x546476, 0x9EB0BD)
    public static let warning = pair(0x994C00, 0xFFAB42)
    public static let danger = pair(0xB82C35, 0xFF8580)
    public static let blue = pair(0x1F66B8, 0x6BADFF)
    public static let line = Color.primary.opacity(0.105)
}

public struct XPinButton: PrimitiveButtonStyle {
    public init(fill: Color? = nil) { self.fill = fill }
    var fill: Color? = nil
    @Environment(\.xpinGlass) private var glass

    @ViewBuilder public func makeBody(configuration: Configuration) -> some View {
        if #available(macOS 26, *), glass {
            if let fill {
                Button(configuration).buttonStyle(.glassProminent).tint(fill)
                    .controlSize(.large).lineLimit(1)
            } else {
                Button(configuration).buttonStyle(.glass).tint(nil as Color?)
                    .controlSize(.large).lineLimit(1)
            }
        } else {
            Button(configuration).buttonStyle(SolidButton(fill: fill))
        }
    }
}

private struct SolidButton: ButtonStyle {
    let fill: Color?
    @Environment(\.isEnabled) private var enabled

    public func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(fill == nil ? Color.primary : XPin.background)
            .padding(.horizontal, 12).frame(height: 34)
            .background(fill ?? Color.primary.opacity(0.065), in: shape)
            .overlay(shape.stroke(XPin.line))
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.68 : 1) : 0.4)
            .modifier(ButtonFeedback(pressed: configuration.isPressed))
    }
}

private struct StateMotion<Key: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    let key: Key
    let duration: Double

    func body(content: Content) -> some View {
        content.animation(reduced ? nil : .easeInOut(duration: duration), value: key)
    }
}

public extension View {
    func motion<Key: Equatable>(_ key: Key, duration: Double = 0.18) -> some View {
        modifier(StateMotion(key: key, duration: duration))
    }

    // Limit replacement to leaf labels and icons, preserving focus in nearby controls.
    func fadingLabel<Key: Hashable>(_ key: Key, duration: Double = 0.2) -> some View {
        ZStack { self.id(key).transition(.opacity) }.motion(key, duration: duration)
    }
}

struct ButtonFeedback: ViewModifier {
    let pressed: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @CoreState private var hovered = false

    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: 8)
                .fill(Color.primary.opacity(hovered && enabled ? 0.06 : 0)).allowsHitTesting(false))
            .scaleEffect(pressed && !reduced ? 0.97 : 1)
            .motion(pressed, duration: 0.1)
            .motion(hovered, duration: 0.1)
            .onHover { hovered = $0 }
    }
}


public struct UpdateVersionLabel: View {
    let action: String
    let version: String

    public init(action: String, version: String) {
        self.action = action
        self.version = version
    }

    public var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.down.circle.fill")
            ViewThatFits(in: .horizontal) {
                Text("\(action) v\(version)").fixedSize()
                Text("v\(version)").fixedSize()
                Text(action)
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(action) v\(version)")
        .help("\(action) v\(version)")
    }
}
