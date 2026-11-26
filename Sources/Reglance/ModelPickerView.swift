import AppKit
import ChatCore
import SwiftUI

/// The pill grows into the picker card (see `modelPickerOverlay`).
struct ModelPickerPill: View {
    let model: ChatModel
    let effort: Effort
    let isExpanded: Bool
    let action: () -> Void
    @Environment(\.modelPickerNamespace) private var heroNamespace

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(ModelLibrary.shared.name(for: model)).font(.system(size: 12.5, weight: .semibold))
                if effort != .automatic {
                    Text("· \(effort.displayName)").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.7)
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(height: 26)
            // A plain fill: the composer is already glass, and glass on glass muddies it.
            .background(ComposerShape.controlFill, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .background {
            // The glass's starting shape. Removed in the same transaction that inserts the
            // card's glass, so SwiftUI grows one frame into the other.
            if !isExpanded, let heroNamespace {
                Capsule().fill(.clear).matchedGeometryEffect(id: ModelPickerHero.id, in: heroNamespace)
            }
        }
        // The pill has become the card.
        .opacity(isExpanded ? 0 : 1)
        .fixedSize()
        .anchorPreference(key: ModelPickerAnchorKey.self, value: .bounds) { $0 }
        .padding(.bottom, 2)
        .help("Choose model and effort")
        .accessibilityLabel("Model and effort")
        .accessibilityValue("\(ModelLibrary.shared.name(for: model)), \(effort.displayName)")
    }
}

struct ModelPickerPanel: View {
    @Binding var model: ChatModel
    @Binding var effort: Effort
    /// Set when only one backend's models may be chosen: an open chat's, or Claude for a
    /// new agent chat.
    var backend: Backend? = nil
    let onDone: () -> Void
    private var library: ModelLibrary { .shared }

    private var backends: [Backend] {
        if let backend { return [backend] }
        return library.backends
    }

    private var efforts: [Effort] { library.efforts(for: model) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "slider.horizontal.3").foregroundStyle(.secondary)
                Text(efforts.count > 1 ? "Model & effort" : "Model").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Done", action: onDone)
                    .font(.system(size: 12, weight: .semibold))
                    .buttonStyle(.plain)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(ComposerShape.controlFill, in: .capsule)
                    .accessibilityLabel("Done choosing model and effort")
            }

            HStack(alignment: .top, spacing: 12) {
                modelColumn
                    .frame(maxWidth: .infinity, alignment: .leading)

                if efforts.count > 1 {
                    RoundedRectangle(cornerRadius: 0.5)
                        .fill(.separator)
                        .frame(width: 1)
                        .frame(maxHeight: .infinity)

                    VStack(alignment: .leading, spacing: 2) {
                        sectionTitle("Effort").padding(.bottom, 3)
                        ForEach(efforts) { level in
                            PickerChoice(isSelected: effort == level, verticalPadding: 6, action: { effort = level; onDone() }) {
                                Text(level.displayName).font(.system(size: 12, weight: effort == level ? .medium : .regular))
                            }
                            .accessibilityLabel("\(level.displayName) effort")
                            .accessibilityValue(effort == level ? "Selected" : "")
                        }
                    }
                    .frame(width: 156, alignment: .leading)
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            Text(efforts.count > 1 ? "More effort allows deeper reasoning and can take longer."
                                   : "This model doesn't offer effort levels.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 438)
        .accessibilityElement(children: .contain)
        // A model from another backend, or one without the chosen effort, falls back to Automatic.
        .onChange(of: model) { _, model in
            if !library.efforts(for: model).contains(effort) { effort = .automatic }
        }
    }

    /// Long lists (OpenCode can offer many models) scroll instead of growing past the screen.
    @ViewBuilder private var modelColumn: some View {
        let rows = backends.reduce(0) { $0 + library.pickerOptions(for: $1, selected: model).count }
        if rows > 6 {
            ScrollView { modelList }.frame(height: 330)
        } else {
            modelList
        }
    }

    private var modelList: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(backends) { backend in
                // One backend keeps the original single "Model" column.
                sectionTitle(backends.count > 1 ? backend.displayName : "Model")
                ForEach(library.pickerOptions(for: backend, selected: model)) { choice in
                    PickerChoice(isSelected: model == choice.model, action: { model = choice.model; onDone() }) {
                        HStack(spacing: 9) {
                            Image(systemName: choice.symbol)
                                .font(.system(size: 15))
                                .frame(width: 20)
                                .foregroundStyle(model == choice.model ? Color.accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(choice.name).font(.system(size: 13, weight: .medium))
                                if !choice.detail.isEmpty {
                                    Text(choice.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .accessibilityLabel(choice.name)
                    .accessibilityValue(model == choice.model ? "Selected" : "")
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.bottom, 4)
    }
}

struct ModelPickerAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

enum ModelPickerHero {
    static let id = "modelPickerHero"
    /// The card reaches slightly past the pill, so the pill sits inside its corner.
    static let outset: CGFloat = 6
}

extension EnvironmentValues {
    @Entry var modelPickerNamespace: Namespace.ID? = nil
}

extension View {
    /// The pill's glass grows into the card, revealing its contents. The card opens over the pill
    /// with its bottom-trailing corner on the pill's. Apply outside the
    /// GlassEffectContainer that holds the pill: the card is its own glass layer,
    /// because overlapping glass in one container fuses into a single shape.
    func modelPickerOverlay(isPresented: Bool, model: Binding<ChatModel>, effort: Binding<Effort>, backend: Backend?,
                            reduceMotion: Bool, onDone: @escaping () -> Void,
                            onFrame: @escaping (CGRect) -> Void = { _ in }) -> some View {
        modifier(ModelPickerOverlay(isPresented: isPresented, model: model, effort: effort, backend: backend,
                                    reduceMotion: reduceMotion, onDone: onDone, onFrame: onFrame))
    }
}

private struct ModelPickerOverlay: ViewModifier {
    let isPresented: Bool
    @Binding var model: ChatModel
    @Binding var effort: Effort
    let backend: Backend?
    let reduceMotion: Bool
    let onDone: () -> Void
    let onFrame: (CGRect) -> Void
    @Namespace private var namespace
    @State private var outsideClicks = OutsideClickMonitor()

    func body(content: Content) -> some View {
        content
            .environment(\.modelPickerNamespace, namespace)
            .background(PickerWindowReader(monitor: outsideClicks))
            .onChange(of: isPresented, initial: true) { _, presented in
                if presented { outsideClicks.start(onOutside: onDone) } else { outsideClicks.stop() }
            }
            .onDisappear { outsideClicks.stop() }
            .overlayPreferenceValue(ModelPickerAnchorKey.self) { anchor in
                GeometryReader { proxy in
                    // Bottom-aligned, so a card taller than this view overflows upward
                    // instead of below the window.
                    ZStack(alignment: .bottomTrailing) {
                        Color.clear
                        if let anchor {
                            let pill = proxy[anchor]
                            card
                                .offset(x: pill.maxX + ModelPickerHero.outset - proxy.size.width,
                                        y: pill.maxY + ModelPickerHero.outset - proxy.size.height)
                        }
                    }
                    // Without the alignment a card taller than this view is centred on it
                    // and hangs below the window (the main window's composer is short).
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottomTrailing)
                }
            }
    }

    private var card: some View {
        ZStack(alignment: .bottomTrailing) {
            if isPresented {
                // An invisible copy sizes the card; the visible card is one glass shape that
                // grows from the pill's frame and reveals the contents as it grows.
                ModelPickerPanel(model: $model, effort: $effort, backend: backend, onDone: onDone)
                    .hidden()
                    .overlay(alignment: .bottomTrailing) {
                        Color.clear
                            .overlay(alignment: .bottomTrailing) {
                                ModelPickerPanel(model: $model, effort: $effort, backend: backend, onDone: onDone)
                                    .fixedSize()
                                    .modifier(PickerContentsReveal())
                            }
                            .clipShape(.rect(cornerRadius: ComposerShape.cornerRadius))
                            .background {
                                Color.clear.glassEffect(.regular, in: .rect(cornerRadius: ComposerShape.cornerRadius))
                            }
                            .matchedGeometryEffect(id: ModelPickerHero.id, in: namespace)
                    }
                    // Not `.identity`: that removes the card at once on close, so it couldn't
                    // shrink back into the pill.
                    .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(PickerCardTransition()))
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.10) : BloomMotion.animation, value: isPresented)
        .fixedSize()
        // An empty frame while closed, so clicks pass through again.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            outsideClicks.cardFrame = $0
            onFrame($0)
        }
    }
}

/// Keeps the card on screen while its glass grows out of the pill and shrinks back into it.
/// matchedGeometryEffect moves the glass. The contents fade through the environment, because a
/// transition on a view inside the card doesn't run when the card is inserted or removed.
/// Opening, the glass appears at once over the pill; closing, it fades as it shrinks, so it
/// melts into the pill fading back in instead of vanishing when it lands.
private struct PickerCardTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .environment(\.pickerContentsShown, phase.isIdentity)
            .opacity(phase == .didDisappear ? 0 : 1)
    }
}

/// The contents sharpen and fade in as the glass grows around them, with the bloom's blur,
/// and blur out as it shrinks back.
private struct PickerContentsReveal: ViewModifier {
    @Environment(\.pickerContentsShown) private var shown

    func body(content: Content) -> some View {
        content
            .blur(radius: shown ? 0 : BloomMotion.startBlur)
            .opacity(shown ? 1 : 0)
    }
}

private extension EnvironmentValues {
    @Entry var pickerContentsShown = true
}

/// Gives the click monitor the window whose coordinates its card frame uses.
private struct PickerWindowReader: NSViewRepresentable {
    let monitor: OutsideClickMonitor

    func makeNSView(context: Context) -> WindowView { WindowView(monitor: monitor) }
    func updateNSView(_ view: WindowView, context: Context) {}

    final class WindowView: NSView {
        let monitor: OutsideClickMonitor

        init(monitor: OutsideClickMonitor) {
            self.monitor = monitor
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func viewDidMoveToWindow() { monitor.window = window }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Closes the picker on a click anywhere outside the card, like a transient popover.
/// A click elsewhere in the same window is consumed so it doesn't also press whatever
/// is underneath (such as the pill, which would reopen the card).
final class OutsideClickMonitor {
    /// The card in its hosting view's coordinates.
    var cardFrame: CGRect = .zero
    weak var window: NSWindow?
    private var monitors: [Any] = []

    func handle(_ event: NSEvent, onOutside: () -> Void) -> NSEvent? {
        guard let window, !cardFrame.isEmpty else { return event }
        guard event.window === window else {
            onOutside()
            return event
        }
        guard let hosting = window.contentView else { return event }
        let point = hosting.convert(event.locationInWindow, from: nil)
        if cardFrame.contains(point) { return event }
        onOutside()
        return nil
    }

    func start(onOutside: @escaping () -> Void) {
        stop()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let local = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            guard let self else { return event }
            return self.handle(event, onOutside: onOutside)
        }
        // Clicks in other apps (the floating panel lets clicks outside its glass through).
        let global = NSEvent.addGlobalMonitorForEvents(matching: clicks) { _ in onOutside() }
        monitors = [local, global].compactMap { $0 }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    isolated deinit { stop() }
}

private struct PickerChoice<Content: View>: View {
    let isSelected: Bool
    var verticalPadding: CGFloat = 10
    let action: () -> Void
    @ViewBuilder var content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                content
                Spacer(minLength: 4)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                    .opacity(isSelected ? 1 : 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.14))
                                     : AnyShapeStyle(.fill.quaternary.opacity(hovering ? 1 : 0)))
            }
            .contentShape(.rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
