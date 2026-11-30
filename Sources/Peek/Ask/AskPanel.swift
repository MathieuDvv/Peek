import AppKit
import WebKit

/// The Ask side panel: a chat with Claude, optionally about the page in the current tab.
final class AskPanel: NSView {
    private weak var controller: BrowserWindowController?
    private let newChat = HoverButton()
    private let scroll = NSScrollView()
    private let session = ChatSession(style: .panel)
    private let composer = AskComposer(placeholder: "Ask anything…", large: false)
    private let pageCard = PageContextCard()
    private let addPage = HoverButton()
    private let close = HoverButton()
    /// Floats the panel over the page or docks it beside it; lit while floating.
    private let floatToggle = HoverButton()
    private let empty = NSStackView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptySub = NSTextField(labelWithString: "")

    /// A tab picked explicitly (from the new tab page); otherwise "this page" means the active tab.
    private var pinnedContext: Tab?
    /// More open tabs to ask about at the same time ("compare these").
    private var extraTabs: [Tab] = []
    private var extraChips: [ChipView] = []
    /// The last page summarized automatically, so it isn't summarized twice.
    private var summarizedURL: URL?

    var usePage = false { didSet { updateToggle() } }


    init(controller: BrowserWindowController) {
        self.controller = controller
        super.init(frame: .zero)
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {

        for (button, icon, tip) in [(newChat, HugeIcon.newChat, "New chat"), (close, .close, "Close (⌘E)"),
                                    (addPage, .add, "Add this page"), (floatToggle, .floatPanel, "Float over the page (⌥⌘E)")] {
            button.image = icon.image(size: 17, label: tip)
            button.contentTintColor = .secondaryLabelColor
            button.toolTip = tip
            button.setAccessibilityLabel(tip.components(separatedBy: " (").first)
            button.target = self
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
        newChat.action = #selector(resetChat)
        close.action = #selector(closePanel)
        addPage.action = #selector(showAddMenu)
        floatToggle.action = #selector(toggleFloating)
        updateFloatToggle()

        let header = NSStackView(views: [newChat, NSView(), floatToggle, close])
        header.spacing = 4 // the toolbar's spacing, so these line up with the tab strip's buttons above
        // The buttons are centered in the row, (row − button) / 2 from its top: the same gap on the sides
        // keeps the corner buttons evenly spaced from both edges.
        header.edgeInsets = NSEdgeInsets(top: 0, left: NavBarView.edge, bottom: 0, right: NavBarView.edge)

        session.openLink = { [weak self] url in self?.controller?.openTab(url: url) }
        session.onChange = { [weak self] in
            guard let self else { return }
            BrowserMotion.setHidden(!self.session.isEmpty, self.empty)
        }
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true

        // Empty state, centered like Dia's.
        let emptyIcon = NSImageView(image: HugeIcon.chatQuestion.image(size: 34, stroke: 1.2))
        emptyIcon.contentTintColor = .secondaryLabelColor
        emptyTitle.stringValue = "Ask about this page"
        emptyTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        emptyTitle.textColor = .secondaryLabelColor
        emptySub.stringValue = "Summaries, explanations, or anything else"
        emptySub.font = .systemFont(ofSize: 13)
        emptySub.textColor = .secondaryLabelColor
        for v in [emptyIcon, emptyTitle, emptySub] { empty.addArrangedSubview(v) }
        empty.orientation = .vertical
        empty.spacing = 6
        empty.setCustomSpacing(14, after: emptyIcon)

        composer.onSubmit = { [weak self] text, _ in self?.send(text) }
        composer.chips.addArrangedSubview(pageCard)
        composer.accessories.addArrangedSubview(addPage)
        pageCard.onRemove = { [weak self] in self?.usePage = false; self?.pinnedContext = nil }

        session.scrollView = scroll
        for v in [header, scroll, empty, composer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            // Same height as the URL row, so these icons line up with the toolbar's.
            header.heightAnchor.constraint(equalToConstant: NavBarView.height),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: -10),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            composer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            composer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            composer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
        updateColors()
        showWelcome()
    }

    @objc private func closePanel() { controller?.closeAsk() }
    @objc private func toggleFloating() { controller?.toggleChatFloating() }

    /// Lit (a soft fill and full-strength icon) while floating; a plain icon while docked.
    private func updateFloatToggle() {
        let tip = isFloating ? "Dock beside the page (⌥⌘E)" : "Float over the page (⌥⌘E)"
        floatToggle.toolTip = tip
        floatToggle.setAccessibilityLabel(isFloating ? "Dock Chat" : "Float Chat")
        floatToggle.setAccessibilityValue(isFloating ? "On" : "Off")
        effectiveAppearance.performAsCurrentDrawingAppearance {
            floatToggle.baseColor = isFloating ? NSColor.labelColor.withAlphaComponent(0.12) : .clear
        }
        floatToggle.contentTintColor = isFloating ? .labelColor : .secondaryLabelColor
    }
    @objc private func addThisPage() { usePage = true; composer.focus() }

    /// The "+" menu: this page, and any other open tab to ask about at the same time.
    @objc private func showAddMenu() {
        guard let controller else { return }
        let menu = NSMenu()
        if controller.activeTab?.isWebPage == true, contextTab == nil {
            let this = menu.addItem(withTitle: "This Page", action: #selector(addThisPage), keyEquivalent: "")
            this.target = self
            menu.addItem(.separator())
        }
        let others = controller.tabs.filter { $0.isWebPage && $0 !== contextTab }
        for tab in others {
            let item = NSMenuItem(title: tab.title, action: #selector(toggleExtra(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tab
            item.state = extraTabs.contains(tab) ? .on : .off
            item.image = tab.favicon.map { img in
                let i = img.copy() as! NSImage
                i.size = NSSize(width: 16, height: 16)
                return i
            }
            menu.addItem(item)
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "No open pages", action: nil, keyEquivalent: "") }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: addPage.bounds.height + 4), in: addPage)
    }

    @objc private func toggleExtra(_ item: NSMenuItem) {
        guard let tab = item.representedObject as? Tab else { return }
        if let i = extraTabs.firstIndex(of: tab) { extraTabs.remove(at: i) } else { extraTabs.append(tab) }
        updateExtraChips()
        composer.focus()
    }

    private func updateExtraChips() {
        extraChips.forEach { $0.removeFromSuperview() }
        extraChips = extraTabs.map { tab in
            let chip = ChipView(title: tab.title, image: tab.favicon ?? HugeIcon.globe.image(size: 14))
            chip.onRemove = { [weak self, weak tab] in
                guard let self, let tab else { return }
                self.extraTabs.removeAll { $0 === tab }
                self.updateExtraChips()
            }
            composer.chips.addArrangedSubview(chip)
            return chip
        }
        updateToggle()
    }

    /// With "summarize pages when opened" on: one summary per newly loaded page.
    func summarizeIfNew(_ tab: Tab) {
        guard usePage, contextTab === tab, let url = tab.url, url != summarizedURL, !session.isResponding else { return }
        summarizedURL = url
        send("/summarize")
    }

    private func updateColors() {
        // Docked: no background, the panel shows the container's color. Floating: its own frosted card.
        updateFloatToggle()
        guard let backdrop else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            backdrop.layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.shadowColor = NSColor.black.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    // MARK: Floating

    /// The frosted card behind the panel while it floats over the page. Made on first use.
    private var backdrop: NSVisualEffectView?
    /// Concentric with the card it floats in (it's inset by `Chrome.inset`), like the page islands.
    static let floatingRadius: CGFloat = Chrome.containerRadius - Chrome.inset

    /// Floating, the panel hovers over the page on its own rounded, shadowed card instead of taking a
    /// column of the window: the page keeps its full width underneath.
    var isFloating = false {
        didSet {
            guard isFloating != oldValue else { return }
            wantsLayer = true
            if isFloating, backdrop == nil {
                let view = NSVisualEffectView()
                view.material = .popover
                view.blendingMode = .withinWindow
                view.state = .active
                view.wantsLayer = true
                view.layer?.cornerRadius = Self.floatingRadius
                view.layer?.cornerCurve = .continuous
                view.layer?.masksToBounds = true
                view.layer?.borderWidth = 0.5
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view, positioned: .below, relativeTo: nil)
                NSLayoutConstraint.activate([
                    view.topAnchor.constraint(equalTo: topAnchor),
                    view.bottomAnchor.constraint(equalTo: bottomAnchor),
                    view.leadingAnchor.constraint(equalTo: leadingAnchor),
                    view.trailingAnchor.constraint(equalTo: trailingAnchor),
                ])
                backdrop = view
            }
            backdrop?.isHidden = !isFloating
            updateFloatToggle()
            layer?.masksToBounds = false
            layer?.shadowOpacity = isFloating ? 0.22 : 0
            layer?.shadowRadius = 18
            layer?.shadowOffset = CGSize(width: 0, height: -6)
            updateColors()
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        if isFloating {
            layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Self.floatingRadius,
                                       cornerHeight: Self.floatingRadius, transform: nil)
        }
    }

    /// Whether keyboard focus is somewhere in the panel (its composer or the conversation).
    var hasFocus: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: self)
    }

    func focusInput() {
        composer.focus()
        updateToggle()
    }

    /// Asks a question from outside the panel (the new tab page), optionally about a specific tab.
    func ask(_ question: String, about tab: Tab?) {
        pinnedContext = tab
        usePage = tab != nil
        send(question)
    }

    private var contextTab: Tab? {
        guard usePage else { return nil }
        if let pinnedContext, controller?.tabs.contains(pinnedContext) == true { return pinnedContext }
        if let t = controller?.activeTab, t.isWebPage { return t }
        return nil
    }

    /// Shows the attached page as Dia's context card, or a "+" to attach it.
    @objc func updateToggle() {
        let canAdd = controller?.activeTab?.isWebPage ?? false
        if let tab = contextTab {
            pageCard.show(tab)
            pageCard.isHidden = false
            addPage.isHidden = controller?.tabs.filter(\.isWebPage).count ?? 0 < 2
            composer.placeholder = extraTabs.isEmpty ? "Ask a question about this page…" : "Ask about these pages…"
            emptyTitle.stringValue = "Ask about this page"
            emptySub.stringValue = "Summaries, explanations, or anything else"
        } else {
            emptyTitle.stringValue = "Ask anything"
            emptySub.stringValue = canAdd ? "Press + to include this page, or type / for shortcuts" : "Questions, ideas, writing help"
            pageCard.isHidden = true
            addPage.isHidden = !canAdd && (controller?.tabs.contains(where: \.isWebPage) != true)
            composer.placeholder = "Ask anything…"
        }
    }

    @objc private func resetChat() {
        session.reset()
        focusInput()
    }

    private func showWelcome() { empty.isHidden = false }

    private func send(_ question: String) {
        let pages = ([contextTab].compactMap { $0 } + extraTabs.filter { controller?.tabs.contains($0) == true })
        var unique: [Tab] = []
        for p in pages where !unique.contains(p) { unique.append(p) }
        session.send(question, about: unique)
    }

}
