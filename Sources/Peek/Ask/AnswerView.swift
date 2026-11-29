import AppKit

/// A full-tab answer page: what you get when you ask a question from the new tab page.
/// The question is the heading, the answer streams underneath, and follow-ups go in the box at the bottom.
final class AnswerView: NSView {
    var search: WebSearch
    let session = ChatSession(style: .page)
    private let scroll = NSScrollView()
    private let composer = AnswerComposer()
    private static let column: CGFloat = 720

    init(search: WebSearch, openLink: @escaping (URL) -> Void) {
        self.search = search
        super.init(frame: .zero)
        wantsLayer = true
        session.openLink = openLink
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        session.scrollView = scroll
        composer.onSubmit = { [weak self] text in self?.session.send(text, about: nil) }
        composer.onStop = { [weak self] in self?.session.stop() }
        session.onChange = { [weak self] in
            guard let self else { return }
            composer.isResponding = session.isResponding
        }

        for v in [scroll, composer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: -10),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            composer.centerXAnchor.constraint(equalTo: centerXAnchor),
            composer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -22),
            composer.widthAnchor.constraint(equalToConstant: Self.column).withPriority(.preferred),
            composer.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
        ])
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Chrome.page.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    func focus() { composer.focus() }

    func ask(_ question: String, about tabs: [Tab]) { session.send(question, about: tabs) }
}
