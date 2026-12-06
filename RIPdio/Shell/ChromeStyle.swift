import SwiftUI
import RIPdioKit

/// The top chrome's look: Rdio's flat 2014 toolbar (the default), or the optional "Modern look"
/// glass toolbar that content scrolls under. Only the toolbar row changes.
enum ChromeStyle: Equatable {
    case classic, modern

    init(modern: Bool) { self = modern ? .modern : .classic }

    /// True when system Liquid Glass is available (macOS 26+). DEBUG `-RIPdioLegacyGlass` forces
    /// the macOS 14 to 25 material fallback, so it can be checked on a newer Mac.
    static var usesSystemGlass: Bool {
        #if DEBUG
        if CommandLine.arguments.contains("-RIPdioLegacyGlass") { return false }
        #endif
        if #available(macOS 26.0, *) { return true }
        return false
    }
}

extension View {
    /// The toolbar row's background: classic gradient and hairline, or glass.
    func rdioToolbarChrome(_ style: ChromeStyle) -> some View {
        modifier(ToolbarChrome(style: style))
    }

    /// A toolbar control's own surface (back/forward pair, search pill): Rdio's bordered fill in
    /// classic, a glass capsule in modern.
    func rdioToolbarControl<S: InsettableShape>(_ style: ChromeStyle, in shape: S, fill: Color? = nil) -> some View {
        modifier(ToolbarControlSurface(style: style, shape: shape, fill: fill))
    }
}

extension View {
    /// In modern only: a glass capsule around a control that is bare in the classic toolbar.
    @ViewBuilder func modernGlass(_ style: ChromeStyle, horizontalPadding: CGFloat) -> some View {
        if style == .modern {
            padding(.horizontal, horizontalPadding)
                .frame(height: 24)
                .rdioToolbarControl(style, in: Capsule())
        } else {
            self
        }
    }
}

private struct ToolbarChrome: ViewModifier {
    let style: ChromeStyle

    func body(content: Content) -> some View {
        switch style {
        case .classic:
            content.background {
                ZStack(alignment: .bottom) {
                    WindowDragArea()
                    LinearGradient(colors: [ShellColor.toolbarTop, Color.rdio(.toolbar)],
                                   startPoint: .top, endPoint: .bottom)
                        .allowsHitTesting(false)
                    ShellColor.toolbarHairline.frame(height: 1).allowsHitTesting(false)
                }
            }
        case .modern:
            content.background {
                ZStack(alignment: .bottom) {
                    GlassBar()
                    WindowDragArea()
                    // A faint edge so the bar reads against white pages too.
                    ShellColor.toolbarHairline.opacity(0.5).frame(height: 0.5).allowsHitTesting(false)
                }
            }
        }
    }
}

/// System Liquid Glass on macOS 26 and later; a translucent material on 14 to 25.
private struct GlassBar: View {
    var body: some View {
        if #available(macOS 26.0, *), ChromeStyle.usesSystemGlass {
            Color.clear
                .glassEffect(.regular, in: Rectangle())
                .allowsHitTesting(false)
        } else {
            Rectangle().fill(.ultraThinMaterial).allowsHitTesting(false)
        }
    }
}

private struct ToolbarControlSurface<S: InsettableShape>: ViewModifier {
    let style: ChromeStyle
    let shape: S
    let fill: Color?

    func body(content: Content) -> some View {
        switch style {
        case .classic:
            content
                .background { if let fill { shape.fill(fill) } else { BorderedFill().clipShape(shape) } }
                .clipShape(shape)
                .overlay(shape.strokeBorder(ShellColor.controlBorder, lineWidth: 1))
        case .modern:
            // Glass on glass washes out, so each control's glass is tinted with the field color and
            // edged, keeping the search pill and the back/forward pair legible over any art.
            if #available(macOS 26.0, *), ChromeStyle.usesSystemGlass {
                content
                    .glassEffect(.regular.tint(ShellColor.field.opacity(0.55)).interactive(), in: shape)
                    .overlay(shape.strokeBorder(ShellColor.controlBorder.opacity(0.7), lineWidth: 0.5))
            } else {
                content
                    .background(.thinMaterial, in: shape)
                    .background(shape.fill(ShellColor.field.opacity(0.4)))
                    .overlay(shape.strokeBorder(ShellColor.controlBorder.opacity(0.7), lineWidth: 0.5))
            }
        }
    }
}
