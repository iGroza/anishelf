import SwiftUI
#if os(iOS)
import UIKit
#endif

enum ShelfStyle {
    private static let themeLock = NSLock()
    private static var _currentTheme: AppAccentTheme = .teal

    static var currentTheme: AppAccentTheme {
        get {
            themeLock.lock()
            defer { themeLock.unlock() }
            return _currentTheme
        }
        set {
            themeLock.lock()
            _currentTheme = newValue
            themeLock.unlock()
        }
    }

    static let background = Color(red: 0.035, green: 0.055, blue: 0.095)
    static let backgroundDeep = Color(red: 0.02, green: 0.035, blue: 0.068)
    static let card = Color(red: 0.075, green: 0.105, blue: 0.16)
    static let elevated = Color(red: 0.11, green: 0.15, blue: 0.22)
    static var accent: Color { currentTheme.color }
    static var accentSecondary: Color { currentTheme.secondaryColor }

    static var ambientBackground: some View {
        ZStack {
            LinearGradient(
                colors: [background, backgroundDeep],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [accent.opacity(0.11), .clear],
                center: .topTrailing,
                startRadius: 20,
                endRadius: 420
            )
            RadialGradient(
                colors: [accentSecondary.opacity(0.09), .clear],
                center: .bottomLeading,
                startRadius: 20,
                endRadius: 460
            )
        }
        .ignoresSafeArea()
    }
}

enum ShelfGlassVariant {
    case regular
    case clear
    case tinted(Color)
    case interactive(Color? = nil)
}

struct ShelfGlassModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let variant: ShelfGlassVariant
    let shape: S

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(solidFill, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
        } else if #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffect(resolvedGlass, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.fill(fallbackTint)
                        .allowsHitTesting(false)
                )
                .overlay(
                    shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                        .allowsHitTesting(false)
                )
        }
    }

    @available(iOS 26.0, macOS 26.0, *)
    private var resolvedGlass: Glass {
        switch variant {
        case .regular:
            return .regular
        case .clear:
            return .clear
        case .tinted(let color):
            return .regular.tint(color)
        case .interactive(let color):
            if let color {
                return .regular.tint(color).interactive()
            }
            return .regular.interactive()
        }
    }

    private var solidFill: Color {
        switch variant {
        case .tinted(let color), .interactive(let color?):
            return color.opacity(0.28)
        default:
            return ShelfStyle.elevated
        }
    }

    private var fallbackTint: Color {
        switch variant {
        case .tinted(let color), .interactive(let color?):
            return color.opacity(0.18)
        case .clear:
            return Color.white.opacity(0.03)
        default:
            return Color.clear
        }
    }
}

struct ShelfGlassContainer<Content: View>: View {
    let spacing: CGFloat?
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

private struct ShelfGlassIDModifier<ID: Hashable & Sendable>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let id: ID
    let namespace: Namespace.ID

    @ViewBuilder
    func body(content: Content) -> some View {
        if !reduceTransparency, #available(iOS 26.0, macOS 26.0, *) {
            content.glassEffectID(id, in: namespace)
        } else {
            content
        }
    }
}

private struct ShelfGlassButtonModifier: ViewModifier {
    let prominent: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            if prominent {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.glass)
            }
        } else {
            if prominent {
                content.buttonStyle(.borderedProminent)
            } else {
                content.buttonStyle(.bordered)
            }
        }
    }
}

extension View {
    func shelfBackground() -> some View {
        self.background(ShelfStyle.ambientBackground)
    }

    func shelfGlass<S: InsettableShape>(_ variant: ShelfGlassVariant = .regular, in shape: S = Capsule()) -> some View {
        modifier(ShelfGlassModifier(variant: variant, shape: shape))
    }

    func shelfGlassID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        modifier(ShelfGlassIDModifier(id: id, namespace: namespace))
    }

    func shelfGlassButton(prominent: Bool = false) -> some View {
        modifier(ShelfGlassButtonModifier(prominent: prominent))
    }

    /// Lightweight zero-blur card surface for content inside ScrollViews/Lists (locked 120fps).
    func shelfCardSurface(cornerRadius: CGFloat = 16, tint: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background(tint?.opacity(0.18) ?? Color.white.opacity(0.07), in: shape)
            .overlay(shape.strokeBorder(tint?.opacity(0.38) ?? Color.white.opacity(0.12), lineWidth: 0.5))
    }

    /// Lightweight zero-blur pill surface for badges/chips inside ScrollViews/Lists.
    func shelfPillSurface(tint: Color? = nil) -> some View {
        self
            .background(tint?.opacity(0.24) ?? Color.white.opacity(0.08), in: Capsule())
            .overlay(Capsule().strokeBorder(tint?.opacity(0.45) ?? Color.white.opacity(0.14), lineWidth: 0.5))
    }

    /// Lightweight zero-blur circular surface for icon buttons inside ScrollViews/Lists.
    func shelfCircleSurface(tint: Color? = nil) -> some View {
        self
            .background(tint?.opacity(0.24) ?? Color.white.opacity(0.08), in: Circle())
            .overlay(Circle().strokeBorder(tint?.opacity(0.45) ?? Color.white.opacity(0.14), lineWidth: 0.5))
    }

    /// Lightweight native button style for scrollable content (avoids .glassEffect Metal passes during scroll).
    @ViewBuilder
    func shelfSurfaceButton(prominent: Bool = false) -> some View {
        if prominent {
            self.buttonStyle(.borderedProminent)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    func shelfBackgroundExtension() -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            self.backgroundExtensionEffect()
        } else {
            self
        }
    }
}

@MainActor
enum ShelfHaptics {
    static func impact(_ style: ImpactStyle = .light) {
        #if os(iOS)
        let generator: UIImpactFeedbackGenerator
        switch style {
        case .light: generator = UIImpactFeedbackGenerator(style: .light)
        case .medium: generator = UIImpactFeedbackGenerator(style: .medium)
        }
        generator.impactOccurred()
        #endif
    }

    static func success() {
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }

    enum ImpactStyle {
        case light, medium
    }
}
