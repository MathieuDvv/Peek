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
    private let empty = NSStackView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptySub = NSTextField(labelWithString: "")

    /// A tab picked explicitly (from the new tab page); otherwise "this page" means the active tab.
    private var pinnedContext: Tab?

    var usePage = false { didSet { updateToggle() } }


    init(controller: BrowserWindowController) {
        self.controller = controller
        super.init(frame: .zero)
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {

        for (button, symbol, tip) in [(newChat, "square.and.pencil", "New chat"), (close, "xmark", "Close (⌘E)"),
                                      (addPage, "plus", "Add this page")] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
            button.contentTintColor = .secondaryLabelColor
            button.toolTip = tip
            button.target = self
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
        newChat.action = #selector(resetChat)
        close.action = #selector(closePanel)
        addPage.action = #selector(addThisPage)

        let header = NSStackView(views: [newChat, NSView(), close])
        header.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)

        session.openLink = { [weak self] url in self?.controller?.openTab(url: url) }
        session.onChange = { [weak self] in self?.empty.isHidden = !(self?.session.isEmpty ?? true) }
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true

        // Empty state, centered like Dia's.
        let emptyIcon = NSImageView(image: NSImage(systemSymbolName: "bubble.left.and.text.bubble.right",
                                                   accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 30, weight: .light))!)
        emptyIcon.contentTintColor = .tertiaryLabelColor
        emptyTitle.stringValue = "Ask about this page"
        emptyTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        emptyTitle.textColor = .secondaryLabelColor
        emptySub.stringValue = "Summaries, explanations, or anything else"
        emptySub.font = .systemFont(ofSize: 13)
        emptySub.textColor = .tertiaryLabelColor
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
    @objc private func addThisPage() { usePage = true; composer.focus() }

    private func updateColors() {
        // No background: the panel shows the container's color.
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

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
            addPage.isHidden = true
            composer.placeholder = "Ask a question about this page…"
            emptyTitle.stringValue = "Ask about this page"
            emptySub.stringValue = "Summaries, explanations, or anything else"
        } else {
            emptyTitle.stringValue = "Ask anything"
            emptySub.stringValue = canAdd ? "Press + to include this page" : "Questions, ideas, writing help"
            pageCard.isHidden = true
            addPage.isHidden = !canAdd
            composer.placeholder = "Ask anything…"
        }
    }

    @objc private func resetChat() {
        session.reset()
        focusInput()
    }

    private func showWelcome() { empty.isHidden = false }

    private func send(_ question: String) { session.send(question, about: contextTab) }

}
