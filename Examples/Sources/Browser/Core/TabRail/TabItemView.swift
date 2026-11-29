import AppKit
import CefChromium
import CefSwiftUI
import SwiftUI

/// One tab in the rail: its icon, title and state, a close button, and its
/// menu. Clicking selects it (⌘-click adds it to the selection, ⇧-click
/// selects the run up to it); dragging moves it.
struct TabItemView: View {
    enum Style { case tab, pinned, pinnedTile, row }

    let tab: CefTab
    let style: Style
    /// A narrow tab shows its close button only under the pointer.
    var isCompact = false

    @Environment(BrowserController.self) private var controller
    @ViewState private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style == .tab ? 8 : 7, style: .continuous)
        HStack(spacing: 6) {
            TabFavicon(tab: tab)
            if style == .tab || style == .row {
                TabTitle(tab: tab).frame(maxWidth: .infinity, alignment: .leading)
                indicators
                closeButton
            }
        }
        .padding(.horizontal, style == .tab || style == .row ? 8 : 0)
        .frame(maxWidth: style == .pinned ? 34 : .infinity)
        .frame(height: style == .pinnedTile ? 36 : 30)
        .frame(width: style == .pinnedTile ? 40 : nil)
        .background {
            shape.fill(.background.opacity(tab.isActive ? 1 : 0))
                .shadow(color: .black.opacity(tab.isActive ? 0.12 : 0), radius: 1, y: 0.5)
            shape.fill(.primary.opacity(!tab.isActive && (isHovered || tab.isSelected) ? 0.08 : style == .tab || style == .row ? 0 : 0.05))
            // A pinned tab is a compact tile of its own, active or not.
            if style == .pinned, !tab.isActive {
                shape.strokeBorder(.separator, lineWidth: 0.5)
            }
        }
        .overlay(alignment: .bottom) { groupBar }
        .overlay(alignment: .leading) {
            if let group = tab.group, style == .row {
                Capsule().fill(group.color.swiftUIColor).frame(width: 3).padding(.vertical, 7).offset(x: -5)
            }
        }
        .contentShape(shape)
        .opacity(tab.isDiscarded ? 0.6 : 1)
        .onHover { isHovered = $0 }
        .onTapGesture { controller.click(tab, modifiers: NSEvent.modifierFlags) }
        .gesture(TapGesture().modifiers(.command).onEnded { controller.click(tab, modifiers: .command) })
        .gesture(TapGesture().modifiers(.shift).onEnded { controller.click(tab, modifiers: .shift) })
        .simultaneousGesture(dragOut)
        .contextMenu { TabMenu(tab: tab) }
        .accessibilityElement(children: .ignore)
        .modifier(TabDescription(tab: tab))
        .accessibilityValue(tab.accessibilityState)
        .accessibilityAddTraits(tab.isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { Task { try? await tab.select() } }
        .accessibilityAction(named: "Close Tab") { tab.close() }
        .accessibilityAction(named: tab.isPinned ? "Unpin Tab" : "Pin Tab") { Task { try? await tab.pin(!tab.isPinned) } }
        .accessibilityAction(named: tab.isMuted ? "Unmute Tab" : "Mute Tab") { tab.setMuted(!tab.isMuted) }
    }

    @ViewBuilder private var indicators: some View {
        if tab.isAudible || tab.isMuted {
            Button {
                tab.setMuted(!tab.isMuted)
            } label: {
                Image(systemName: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .help(tab.isMuted ? "Unmute Tab" : "Mute Tab")
        }
        if tab.alerts.contains(.recording) || tab.alerts.contains(.capturing) {
            Image(systemName: "record.circle").font(.system(size: 10)).foregroundStyle(.red)
        }
    }

    @ViewBuilder private var closeButton: some View {
        if isHovered || (tab.isActive && !isCompact) {
            Button {
                tab.close()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .contentShape(.rect)
            }
            .buttonStyle(CloseButtonStyle())
            .help("Close Tab (⌘W)")
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var groupBar: some View {
        if let group = tab.group, style == .tab {
            Capsule()
                .fill(group.color.swiftUIColor)
                .frame(height: 2)
                .padding(.horizontal, 8)
                .offset(y: 1)
        }
    }

    /// Dragging a tab: an AppKit drag of the tab, so it can land in any
    /// window's rail, in Finder as its address, or outside every window,
    /// which moves it into a new one.
    private var dragOut: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { _ in controller.beginDrag(of: tab) }
    }
}

/// A tab's title, drawn by Core Animation and following the tab's title
/// itself.
///
/// Some pages change their title many times a second (a clock, a
/// counter). Shown with SwiftUI's `Text`, each change is a transaction of
/// the window's top bar, laid out again in the next display cycle. Drawn
/// by an `NSView`, each change is still a display cycle of the window
/// (layout, drag regions, drawing) and a wake-up of its own. Here a change
/// only sets a text layer's string, committed at once; neither SwiftUI
/// nor AppKit's display cycle hears of it. Its height is fixed and it
/// takes the width it is offered, so a new title never changes the rail's
/// layout.
struct TabTitle: NSViewRepresentable {
    let tab: CefTab

    func makeNSView(context: Context) -> TabTitleLabel { TabTitleLabel(tab: tab) }

    func updateNSView(_ label: TabTitleLabel, context: Context) {
        label.tab = tab
        label.isActive = tab.isActive
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TabTitleLabel, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 120, height: TabTitleLabel.height)
    }
}

/// The view of ``TabTitle``.
final class TabTitleLabel: NSView {
    static let height: CGFloat = 15

    var tab: CefTab {
        didSet { if tab !== oldValue { follow() } }
    }

    var isActive = false {
        didSet { if isActive != oldValue { updateStyle() } }
    }

    private let text = CATextLayer()
    private var title = ""
    /// Which `follow()` an observation belongs to: a new tab starts again.
    private var generation = 0

    init(tab: CefTab) {
        self.tab = tab
        super.init(frame: .zero)
        wantsLayer = true
        text.truncationMode = .end
        text.isWrapped = false
        // A new title appears at once, not faded in.
        text.actions = ["contents": NSNull(), "string": NSNull(), "bounds": NSNull(), "position": NSNull(),
                        "foregroundColor": NSNull(), "font": NSNull(), "fontSize": NSNull()]
        layer?.addSublayer(text)
        updateStyle()
        follow()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }
    override var isFlipped: Bool { true }
    // The tab around it is the accessibility element, labelled with the title.
    override func isAccessibilityElement() -> Bool { false }
    override func viewDidChangeEffectiveAppearance() { updateStyle() }

    override func viewDidChangeBackingProperties() {
        text.contentsScale = window?.backingScaleFactor ?? 2
    }

    override func layout() {
        super.layout()
        // One line, centred: the layer is as tall as the font's line.
        let font = Self.font(isActive: isActive)
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        text.frame = CGRect(x: 0, y: ((bounds.height - lineHeight) / 2).rounded(), width: bounds.width, height: lineHeight)
    }

    private static func font(isActive: Bool) -> NSFont {
        NSFont.systemFont(ofSize: 12, weight: isActive ? .medium : .regular)
    }

    private func updateStyle() {
        let font = Self.font(isActive: isActive)
        text.font = font
        text.fontSize = font.pointSize
        var color: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = (isActive ? NSColor.labelColor : NSColor.secondaryLabelColor).cgColor
        }
        text.foregroundColor = color
        needsLayout = true
    }

    /// Shows the title, then follows its next change.
    private func follow() {
        generation += 1
        let current = generation
        let title = withObservationTracking { tab.displayTitle } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        guard title != self.title else { return }
        self.title = title
        // A transaction of its own: alone in this pass of the run loop, the
        // change goes to the screen now, while the main thread is awake,
        // rather than waiting for the next display frame, which wakes it
        // once more. With other changes pending, it waits for them.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        text.string = title
        CATransaction.commit()
    }
}

/// A tab's tooltip and VoiceOver label, which follow its title: as
/// ``TabTitle``, kept out of the tab's own body. A title that changes many
/// times a second reaches them at most once a second (``SettledTitle``),
/// so such a page does not update the rail with every change.
struct TabDescription: ViewModifier {
    let tab: CefTab
    @ViewState private var title = SettledTitle()

    func body(content: Content) -> some View {
        content
            .help(title.helpText)
            .accessibilityLabel(title.displayTitle)
            .task(id: ObjectIdentifier(tab)) { title.follow(tab) }
    }
}

/// A tab's title and tooltip text: a change applies at once after a second
/// without one, and at most once a second while the title keeps changing.
/// Changes held back wait for one shared deadline, so tabs that keep
/// changing their titles wake the app once a second between them, not
/// once each.
@MainActor @Observable
final class SettledTitle {
    private(set) var displayTitle = ""
    private(set) var helpText = ""

    @ObservationIgnored private weak var tab: CefTab?
    @ObservationIgnored private var lastApplied = ContinuousClock.now - .seconds(10)
    @ObservationIgnored private var isHeld = false
    @ObservationIgnored private var generation = 0

    /// The titles held back, applied together when `deadline` passes.
    private static var held: [SettledTitle] = []
    private static var isDeadlineSet = false

    func follow(_ tab: CefTab) {
        self.tab = tab
        generation += 1
        apply()
        observe(generation)
    }

    private func observe(_ current: Int) {
        guard let tab else { return }
        withObservationTracking {
            _ = tab.displayTitle
            _ = tab.helpText
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.changed()
                self.observe(current)
            }
        }
    }

    private func changed() {
        guard ContinuousClock.now - lastApplied < .seconds(1) else {
            apply()
            return
        }
        guard !isHeld else { return }
        isHeld = true
        Self.held.append(self)
        guard !Self.isDeadlineSet else { return }
        Self.isDeadlineSet = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                let due = SettledTitle.held
                SettledTitle.held = []
                SettledTitle.isDeadlineSet = false
                for title in due {
                    title.isHeld = false
                    title.apply()
                }
            }
        }
    }

    private func apply() {
        guard let tab else { return }
        lastApplied = .now
        if displayTitle != tab.displayTitle { displayTitle = tab.displayTitle }
        if helpText != tab.helpText { helpText = tab.helpText }
    }
}

/// A tab's favicon, a spinner while it loads, or a symbol.
struct TabFavicon: View {
    let tab: CefTab
    @Environment(BrowserController.self) private var controller

    var body: some View {
        Group {
            if tab.isLoading {
                ProgressView().controlSize(.mini)
            } else if let favicon = tab.favicon {
                Image(nsImage: favicon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: controller.isStartPage(tab.url) ? "square.grid.2x2"
                        : BrowserPages.isInternal(tab.url) ? "gearshape" : "globe")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 16, height: 16)
        .saturation(tab.isDiscarded ? 0 : 1)
        .overlay(alignment: .bottomTrailing) {
            if tab.window?.profile.isIncognito == true {
                Image(systemName: "hand.raised.fill").font(.system(size: 6, weight: .bold)).foregroundStyle(.tint)
                    .offset(x: 3, y: 3)
            }
        }
    }
}

/// A group's coloured chip: its name, or a dot for a group without one.
/// Clicking it collapses or expands the group.
struct GroupHeaderView: View {
    let group: CefTabGroup
    let axis: TabRail.Axis

    @Environment(BrowserController.self) private var controller
    @ViewState private var isRenaming = false
    @ViewState private var name = ""

    static func width(for title: String) -> CGFloat {
        title.isEmpty ? 22 : min(140, CGFloat(title.count) * 7 + 22)
    }

    var body: some View {
        let isCollapsed = controller.isCollapsed(group)
        Button {
            controller.toggleCollapsed(group)
        } label: {
            HStack(spacing: 4) {
                if axis == .vertical {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                        .foregroundStyle(.secondary)
                }
                if group.title.isEmpty {
                    Circle().fill(group.color.swiftUIColor).frame(width: 10, height: 10)
                } else {
                    Text(group.title)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .foregroundStyle(.white)
                        .background(group.color.swiftUIColor, in: .capsule)
                }
                if axis == .vertical { Spacer(minLength: 0) }
                if isCollapsed, axis == .vertical {
                    Text("\(group.tabs.count)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: axis == .vertical ? .infinity : nil, minHeight: 28)
            .padding(.horizontal, axis == .vertical ? 6 : 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu { GroupMenu(group: group, rename: { name = group.title; isRenaming = true }) }
        .popover(isPresented: $isRenaming) {
            TextField("Group Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .padding(10)
                .onSubmit {
                    isRenaming = false
                    Task { try? await group.setTitle(name) }
                }
        }
        .help(group.title.isEmpty ? "Tab group" : group.title)
        .accessibilityLabel(group.title.isEmpty ? "Tab group" : "\(group.title) group")
        .accessibilityValue("\(group.tabs.count) tabs, \(isCollapsed ? "collapsed" : "expanded")")
        .accessibilityAction(named: isCollapsed ? "Expand" : "Collapse") { controller.toggleCollapsed(group) }
    }
}

private struct CloseButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Styled(configuration: configuration)
    }

    private struct Styled: View {
        let configuration: ButtonStyleConfiguration
        @ViewState private var isHovered = false

        var body: some View {
            configuration.label
                .background(.primary.opacity(configuration.isPressed ? 0.18 : isHovered ? 0.1 : 0), in: .rect(cornerRadius: 4))
                .onHover { isHovered = $0 }
        }
    }
}

extension CefTabGroup.Color {
    /// Chrome's group colours, as SwiftUI colours.
    var swiftUIColor: Color {
        switch self {
        case .grey: Color(.systemGray)
        case .blue: Color(.systemBlue)
        case .red: Color(.systemRed)
        case .yellow: Color(.systemYellow)
        case .green: Color(.systemGreen)
        case .pink: Color(.systemPink)
        case .purple: Color(.systemPurple)
        case .cyan: Color(.systemTeal)
        case .orange: Color(.systemOrange)
        }
    }

    var name: String {
        switch self {
        case .grey: "Grey"
        case .blue: "Blue"
        case .red: "Red"
        case .yellow: "Yellow"
        case .green: "Green"
        case .pink: "Pink"
        case .purple: "Purple"
        case .cyan: "Cyan"
        case .orange: "Orange"
        }
    }
}

extension CefTab {
    /// The title the rail shows: "New Tab" for a blank page, the host for a
    /// page without a title.
    var displayTitle: String {
        guard let url, url.absoluteString != "about:blank" else { return "New Tab" }
        let title = page?.title ?? self.title
        guard !title.isEmpty, title != url.absoluteString else { return url.host() ?? url.absoluteString }
        return title
    }

    var helpText: String {
        var lines = [displayTitle]
        if let host = url?.host() { lines.append(host) }
        if isDiscarded { lines.append("Asleep to save memory") }
        return lines.joined(separator: "\n")
    }

    var accessibilityState: String {
        var parts: [String] = []
        if let window, let index = window.tabs.firstIndex(where: { $0 === self }) {
            parts.append("Tab \(index + 1) of \(window.tabs.count)")
        }
        if isPinned { parts.append("pinned") }
        if let group { parts.append(group.title.isEmpty ? "in a group" : "in group \(group.title)") }
        if isMuted { parts.append("muted") } else if isAudible { parts.append("playing sound") }
        if isLoading { parts.append("loading") }
        if isDiscarded { parts.append("asleep") }
        return parts.joined(separator: ", ")
    }
}
