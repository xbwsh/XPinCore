import SwiftUI

// Keep the deployment target independent of the SDK used for the build.
extension EnvironmentValues {
    var xpinGlass: Bool {
        if #available(macOS 26, *) {
            return !accessibilityReduceTransparency && colorSchemeContrast != .increased
        }
        return false
    }
}

enum SidebarPage: Int { case devices, records, analysis }
struct SidebarTabs: View {
    @Binding var page: SidebarPage
    let count: Int
    let hasAnalysis: Bool
    @Namespace private var selection
    @Environment(\.xpinGlass) private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if #available(macOS 26, *), glass {
            HStack(spacing: 2) {
                tab(.devices, "设备", icon: "iphone")
                tab(.records, "记录 \(count)", icon: "clock")
                if hasAnalysis { tab(.analysis, "分析", icon: "chart.xyaxis.line") }
            }
            .background {
                // Keep the labels outside the glass compositing layer.
                GlassEffectContainer {
                    GeometryReader { proxy in
                        let width = hasAnalysis ? (proxy.size.width - 4) / 3 : (proxy.size.width - 2) / 2
                        Color.clear.frame(width: width, height: proxy.size.height)
                            .glassEffect(.regular.tint(XPin.brand.opacity(0.12)), in: Capsule())
                            .glassEffectID("sidebarSelection", in: selection)
                            .glassEffectTransition(reduceMotion ? .identity : .matchedGeometry)
                            .offset(x: CGFloat(page.rawValue) * (width + 2))
                    }
                }
                .allowsHitTesting(false)
            }
            .padding(3)
            .background(Color.primary.opacity(0.055), in: Capsule())
            .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: page)
        } else {
            Picker("侧栏", selection: $page) {
                Text("设备").tag(SidebarPage.devices)
                Text("记录 \(count)").tag(SidebarPage.records)
                if hasAnalysis { Text("分析").tag(SidebarPage.analysis) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
        }
    }

    @available(macOS 26, *)
    private func tab(_ target: SidebarPage, _ title: String, icon: String) -> some View {
        let selected = page == target
        return Button { page = target } label: {
            HStack(spacing: hasAnalysis ? 4 : 6) {
                if !hasAnalysis || target != .records || count < 100 {
                    Image(systemName: icon)
                }
                Text(title).lineLimit(1).monospacedDigit().minimumScaleFactor(0.82)
            }
            .font(.system(size: hasAnalysis ? 12 : 13, weight: .semibold))
            .foregroundStyle(selected ? XPin.brand : XPin.muted)
            .frame(maxWidth: .infinity, minHeight: 30)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SidebarTools: ViewModifier {
    @Environment(\.xpinGlass) private var glass

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, glass ? 9 : 14)
            .frame(height: glass ? 36 : 50)
            .background {
                if #available(macOS 26, *), glass {
                    Color.clear.glassEffect(.regular, in: Capsule())
                }
            }
            .padding(.horizontal, glass ? 10 : 0)
            .frame(height: glass ? 56 : 50)
            .overlay(alignment: .top) {
                if !glass { Rectangle().fill(XPin.line).frame(height: 1) }
            }
    }
}

private struct PanelSurface: ViewModifier {
    let fallback: Color
    @Environment(\.xpinGlass) private var glass

    func body(content: Content) -> some View {
        // The popover or sheet supplies its own material.
        content.background((glass ? Color.clear : fallback).ignoresSafeArea())
    }
}

public extension View {
    func xpinSidebar() -> some View {
        // Only the background extends behind the window controls.
        frame(width: 256).background {
            XPin.rail
                .overlay(alignment: .trailing) {
                    Rectangle().fill(XPin.line).frame(width: 1)
                }
                .ignoresSafeArea()
        }
    }

    func xpinSidebarTools() -> some View { modifier(SidebarTools()) }

    func xpinPanelSurface(fallback: Color = XPin.surface) -> some View {
        modifier(PanelSurface(fallback: fallback))
    }
}

private struct PrimaryAction: ViewModifier {
    let tint: Color
    @Environment(\.xpinGlass) private var glass

    func body(content: Content) -> some View {
        if #available(macOS 26, *), glass {
            content.buttonStyle(.glassProminent).tint(tint)
        } else {
            content.buttonStyle(.borderedProminent).tint(tint)
        }
    }
}

public extension View {
    func xpinPrimaryAction(tint: Color = XPin.brand) -> some View {
        modifier(PrimaryAction(tint: tint))
    }
}

/// Search fields, compact menus and floating feedback share the same accessibility fallback.
public struct XPinSearchField: View {
    let prompt: String
    @Binding var text: String
    @Environment(\.xpinGlass) private var glass
    @FocusState private var focused: Bool

    public init(_ prompt: String, text: Binding<String>) {
        self.prompt = prompt
        _text = text
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(XPin.muted)
            TextField(prompt, text: $text).textFieldStyle(.plain).focused($focused)
            if !text.isEmpty {
                Button { text = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(XPin.muted).accessibilityLabel("清空搜索")
            }
        }
        .padding(.vertical, 8).padding(.horizontal, glass ? 11 : 8)
        .background {
            if #available(macOS 26, *), glass {
                Color.clear.glassEffect(.regular, in: Capsule())
                    .overlay(Capsule().stroke(focused ? XPin.brand.opacity(0.65) : .clear))
            } else {
                RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.055))
            }
        }
    }
}

public struct XPinSegments<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [Value]
    let title: (Value) -> String
    @Namespace private var group
    @Environment(\.xpinGlass) private var glass
    @Environment(\.accessibilityReduceMotion) private var reduced

    public init(_ label: String, selection: Binding<Value>, options: [Value], title: @escaping (Value) -> String) {
        self.label = label
        _selection = selection
        self.options = options
        self.title = title
    }

    public var body: some View {
        if #available(macOS 26, *), glass {
            glassPicker
        } else {
            picker.pickerStyle(.segmented)
        }
    }

    private var picker: some View {
        Picker(label, selection: $selection) {
            ForEach(options, id: \.self) { option in Text(title(option)).tag(option) }
        }.labelsHidden()
    }

    @available(macOS 26, *)
    @ViewBuilder private var glassPicker: some View {
        #if canImport(SwiftUI, _version: 8.0)
        if #available(macOS 27, *) {
            picker.pickerStyle(.tabs).controlSize(.large)
        } else {
            glassSegments
        }
        #else
        glassSegments
        #endif
    }

    @available(macOS 26, *)
    private var glassSegments: some View {
        GlassEffectContainer(spacing: 2) {
            HStack(spacing: 2) {
                ForEach(options, id: \.self) { option in
                    let selected = selection == option
                    Button { selection = option } label: {
                        Text(title(option)).font(.system(size: 12, weight: .medium))
                            .foregroundStyle(selected ? XPin.brand : XPin.muted)
                            .lineLimit(1).frame(maxWidth: .infinity).frame(height: 25)
                            .background {
                                if selected {
                                    Color.clear.glassEffect(.regular.tint(XPin.brand.opacity(0.10)), in: Capsule())
                                        .glassEffectID("selection", in: group)
                                        .glassEffectTransition(reduced ? .identity : .matchedGeometry)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .padding(3).background(Color.primary.opacity(0.055), in: Capsule())
        .animation(reduced ? nil : .smooth, value: selection)
        .accessibilityElement(children: .contain).accessibilityLabel(label)
    }
}

private struct CompactControl: ViewModifier {
    let selection: String?
    @Environment(\.xpinGlass) private var glass

    func body(content: Content) -> some View {
        if #available(macOS 26, *), glass {
            if let selection {
                Menu {
                    content.labelsHidden().pickerStyle(.inline)
                } label: {
                    Label(selection, systemImage: "chevron.down")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, minHeight: 26)
                .glassEffect(.regular, in: Capsule()).help(selection)
            } else {
                content.buttonStyle(.glass).tint(nil as Color?)
            }
        } else if selection != nil {
            content
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

private struct FloatingFeedback: ViewModifier {
    let toast: Bool
    @Environment(\.xpinGlass) private var glass

    func body(content: Content) -> some View {
        if #available(macOS 26, *), glass {
            content.foregroundStyle(.primary)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: toast ? 18 : 12))
        } else if toast {
            content.foregroundStyle(.white).tint(.white)
                .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 9))
        } else {
            content.background(XPin.background.opacity(0.97), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(.primary.opacity(0.16)))
                .shadow(color: .black.opacity(0.22), radius: 4, y: 2)
        }
    }
}

public extension View {
    func xpinToolButton() -> some View { modifier(CompactControl(selection: nil)) }
    func xpinFilterMenu(_ selection: String) -> some View { modifier(CompactControl(selection: selection)) }
    func xpinTooltip() -> some View { modifier(FloatingFeedback(toast: false)) }
    func xpinToast() -> some View { modifier(FloatingFeedback(toast: true)) }
}
