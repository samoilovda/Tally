import AppKit
import SwiftUI
import TallyCore

struct CalculatorEditorView: NSViewRepresentable {
    let sheetID: UUID?
    let text: String
    let isReadOnly: Bool
    let rates: CurrencyRates
    let today: CalendarDate
    let onTextChange: (String) -> Void
    let onCopied: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTextChange: onTextChange, onCopied: onCopied)
    }

    func makeNSView(context: Context) -> CalculatorSplitContainerView {
        let container = CalculatorSplitContainerView()
        container.textView.delegate = context.coordinator
        container.textView.layoutManager?.delegate = context.coordinator
        container.resultsView.onCopyLine = { [weak coordinator = context.coordinator] lineIndex in
            coordinator?.copyResult(at: lineIndex, in: container)
        }
        context.coordinator.container = container
        context.coordinator.syncFromSwiftUI(
            sheetID: sheetID,
            text: text,
            isReadOnly: isReadOnly,
            rates: rates,
            today: today,
            forceReloadText: true
        )
        return container
    }

    func updateNSView(_ nsView: CalculatorSplitContainerView, context: Context) {
        context.coordinator.onTextChange = onTextChange
        context.coordinator.onCopied = onCopied
        context.coordinator.syncFromSwiftUI(
            sheetID: sheetID,
            text: text,
            isReadOnly: isReadOnly,
            rates: rates,
            today: today,
            forceReloadText: false
        )
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, NSLayoutManagerDelegate {
        var onTextChange: (String) -> Void
        var onCopied: (String) -> Void
        weak var container: CalculatorSplitContainerView?

        private let engine = TallyEngine()
        private var currentSheetID: UUID?
        private var currentRates: CurrencyRates = .empty
        private var currentToday: CalendarDate = .todayLocal()
        private var isProgrammaticUpdate = false
        private var pendingEvalWorkItem: DispatchWorkItem?
        private var latestResults: [LineResult] = []
        private var latestLineStarts: [Int] = [0]

        init(onTextChange: @escaping (String) -> Void, onCopied: @escaping (String) -> Void) {
            self.onTextChange = onTextChange
            self.onCopied = onCopied
        }

        func syncFromSwiftUI(
            sheetID: UUID?,
            text: String,
            isReadOnly: Bool,
            rates: CurrencyRates,
            today: CalendarDate,
            forceReloadText: Bool
        ) {
            guard let container else { return }
            let sheetChanged = (sheetID != currentSheetID) || forceReloadText
            let contextChanged = (rates != currentRates) || (today != currentToday)

            currentSheetID = sheetID
            currentRates = rates
            currentToday = today

            container.textView.isEditable = !isReadOnly

            if sheetChanged {
                pendingEvalWorkItem?.cancel()
                pendingEvalWorkItem = nil
                isProgrammaticUpdate = true
                if container.textView.string != text {
                    container.textView.string = text
                }
                // Always: otherwise ⌘Z in an empty new sheet restores text of the previous one.
                container.textView.undoManager?.removeAllActions()
                container.textView.setSelectedRange(NSRange(location: 0, length: 0))
                container.scrollView.contentView.scroll(to: .zero)
                container.scrollView.reflectScrolledClipView(container.scrollView.contentView)
                isProgrammaticUpdate = false
                evaluateAndUpdateResults(for: text)
            } else if contextChanged {
                evaluateAndUpdateResults(for: container.textView.string)
            }
        }

        func textDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate, let container else { return }
            let text = container.textView.string
            onTextChange(text)

            // Fast path: evaluate synchronously for normal sheets; coalesce slightly for very large sheets (1000+ lines)
            // so typing stays completely responsive without disturbing selection, undo, or IME.
            let approxLineCount = text.utf8.count / 16
            if approxLineCount > 400 {
                pendingEvalWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self, weak container] in
                    guard let self, let container else { return }
                    self.evaluateAndUpdateResults(for: container.textView.string)
                }
                pendingEvalWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.015, execute: work)
            } else {
                pendingEvalWorkItem?.cancel()
                pendingEvalWorkItem = nil
                evaluateAndUpdateResults(for: text)
            }
        }

        nonisolated func layoutManager(
            _ layoutManager: NSLayoutManager,
            didCompleteLayoutFor textContainer: NSTextContainer?,
            atEnd layoutFinishedFlag: Bool
        ) {
            DispatchQueue.main.async { [weak self] in
                self?.container?.resultsView.needsDisplay = true
            }
        }

        private func evaluateAndUpdateResults(for text: String) {
            guard let container else { return }
            let starts = Self.computeUTF16LineStarts(text)
            let context = EvaluationContext(today: currentToday, rates: currentRates)
            let results = engine.evaluate(sheet: text, context: context)
            self.latestLineStarts = starts
            self.latestResults = results
            container.resultsView.update(results: results, lineStarts: starts)
        }

        func copyResult(at lineIndex: Int, in container: CalculatorSplitContainerView) {
            guard lineIndex >= 0 && lineIndex < latestResults.count,
                  let clip = latestResults[lineIndex].clipboardString else { return }

            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(clip, forType: .string)

            container.resultsView.flashCopied(lineIndex: lineIndex)
            onCopied(clip)

            if let window = container.window {
                NSAccessibility.post(
                    element: window,
                    notification: .announcementRequested,
                    userInfo: [
                        .announcement: "Скопировано: \(clip)",
                        .priority: NSAccessibilityPriorityLevel.high.rawValue
                    ]
                )
            }
        }

        private static func computeUTF16LineStarts(_ text: String) -> [Int] {
            var starts: [Int] = [0]
            var offset = 0
            for unit in text.utf16 {
                offset += 1
                if unit == 0x000A { // '\n'
                    starts.append(offset)
                }
            }
            return starts
        }
    }
}

// MARK: - Split Container View

@MainActor
final class CalculatorSplitContainerView: NSView {
    let scrollView: NSScrollView
    let textView: TallyTextView
    let resultsView: ResultsColumnView

    private let resultsColumnWidth: CGFloat = 210

    override init(frame frameRect: NSRect) {
        // Explicitly set up TextKit 1 stack for deterministic, fast lineFragmentRect geometry.
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)

        let textContainer = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        textContainer.heightTracksTextView = false
        layoutManager.addTextContainer(textContainer)

        let tv = TallyTextView(frame: .zero, textContainer: textContainer)
        self.textView = tv

        let sv = NSScrollView(frame: .zero)
        sv.hasVerticalScroller = true
        sv.hasHorizontalScroller = false
        sv.autohidesScrollers = true
        sv.borderType = .noBorder
        sv.drawsBackground = true
        sv.backgroundColor = .textBackgroundColor
        sv.documentView = tv
        sv.contentView.postsBoundsChangedNotifications = true
        self.scrollView = sv

        let rv = ResultsColumnView(scrollView: sv, textView: tv)
        self.resultsView = rv

        super.init(frame: frameRect)
        configureTextView()
        setupLayout()
        setupObservers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureTextView() {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = 6

        let editorFont = NSFont.systemFont(ofSize: 15, weight: .regular)
        textView.font = editorFont
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.backgroundColor = .textBackgroundColor
        textView.drawsBackground = true
        textView.defaultParagraphStyle = paragraphStyle
        textView.typingAttributes = [
            .font: editorFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle
        ]
        textView.textContainerInset = NSSize(width: 14, height: 14)

        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true

        // Disable all automatic text substitutions per specification.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false

        textView.setAccessibilityLabel("Редактор вычислений")
        textView.setAccessibilityRole(.textArea)
    }

    private func setupLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        resultsView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(scrollView)
        addSubview(resultsView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.trailingAnchor.constraint(equalTo: resultsView.leadingAnchor),

            resultsView.topAnchor.constraint(equalTo: topAnchor),
            resultsView.bottomAnchor.constraint(equalTo: bottomAnchor),
            resultsView.trailingAnchor.constraint(equalTo: trailingAnchor),
            resultsView.widthAnchor.constraint(equalToConstant: resultsColumnWidth)
        ])
    }

    private func setupObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(editorGeometryDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(editorGeometryDidChange(_:)),
            name: NSView.frameDidChangeNotification,
            object: textView
        )
    }

    @objc private func editorGeometryDidChange(_ notification: Notification) {
        resultsView.needsDisplay = true
    }

    override func layout() {
        super.layout()
        resultsView.needsDisplay = true
    }
}

// MARK: - Plain-Text NSTextView Subclass

@MainActor
final class TallyTextView: NSTextView {
    override func paste(_ sender: Any?) {
        pasteAsPlainText(sender)
    }
}

// MARK: - Aligned Results Column View

@MainActor
final class ResultsColumnView: NSView {
    private weak var scrollView: NSScrollView?
    private weak var textView: NSTextView?

    private var results: [LineResult] = []
    private var lineStarts: [Int] = [0]

    private var visibleHitTargets: [(lineIndex: Int, rect: NSRect, displayText: String)] = []
    private var hoveredLineIndex: Int? = nil
    private var copiedLineIndex: Int? = nil
    private var copyFlashWorkItem: DispatchWorkItem?
    private var trackingAreaRef: NSTrackingArea?

    var onCopyLine: ((Int) -> Void)?

    private let resultFont = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium)
    private let badgeFont = NSFont.systemFont(ofSize: 11, weight: .medium)

    override var isFlipped: Bool { true }

    init(scrollView: NSScrollView, textView: NSTextView) {
        self.scrollView = scrollView
        self.textView = textView
        super.init(frame: .zero)
        // Views do not clip by default: scrolled results would be drawn over the top bar.
        clipsToBounds = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("Результаты вычислений")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(results: [LineResult], lineStarts: [Int]) {
        self.results = results
        self.lineStarts = lineStarts
        self.needsDisplay = true
    }

    func flashCopied(lineIndex: Int) {
        copiedLineIndex = lineIndex
        needsDisplay = true
        copyFlashWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.copiedLineIndex = nil
                self?.needsDisplay = true
            }
        }
        copyFlashWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: item)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hit = visibleHitTargets.first { $0.rect.contains(point) }?.lineIndex
        if hit != hoveredLineIndex {
            hoveredLineIndex = hit
            needsDisplay = true
        }
        if hit != nil {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredLineIndex != nil {
            hoveredLineIndex = nil
            needsDisplay = true
        }
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let hit = visibleHitTargets.first(where: { $0.rect.contains(point) }) {
            onCopyLine?(hit.lineIndex)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // Forward vertical scrolling over the results column seamlessly to the editor scroll view!
        scrollView?.scrollWheel(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Same opaque surface as the editor + vertical divider
        NSColor.textBackgroundColor.setFill()
        bounds.fill()

        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()

        visibleHitTargets.removeAll(keepingCapacity: true)

        guard let scrollView, let textView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer,
              let textStorage = textView.textStorage else {
            return
        }

        let textLength = textStorage.length
        guard textLength > 0, !results.isEmpty, !lineStarts.isEmpty else { return }

        let visibleDocRect = scrollView.documentVisibleRect
        let origin = textView.textContainerOrigin

        // Translate visible rect into text container coordinates
        let containerVisibleRect = NSRect(
            x: 0,
            y: max(0, visibleDocRect.minY - origin.y - 40),
            width: textContainer.containerSize.width,
            height: visibleDocRect.height + 80
        )

        let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: containerVisibleRect, in: textContainer)
        let visibleCharRange = layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil)

        let firstLine = max(0, lineIndex(containingUTF16Offset: visibleCharRange.location) - 1)
        let lastOffset = min(textLength, visibleCharRange.location + visibleCharRange.length)
        let lastLine = min(results.count - 1, lineIndex(containingUTF16Offset: lastOffset) + 1)

        guard firstLine <= lastLine else { return }

        let rightPadding: CGFloat = 14
        let leftPadding: CGFloat = 10
        let availableWidth = max(20, bounds.width - leftPadding - rightPadding)

        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .right
        paragraphStyle.lineBreakMode = .byTruncatingHead

        let numGlyphs = layoutManager.numberOfGlyphs
        let resultLineHeight = ceil(resultFont.ascender - resultFont.descender + resultFont.leading)

        for lineIdx in firstLine...lastLine {
            let lineResult = results[lineIdx]
            guard lineResult.value != nil else { continue }
            guard lineIdx < lineStarts.count else { continue }

            let charOffset = lineStarts[lineIdx]
            guard charOffset < textLength else { continue }

            let glyphIndex = layoutManager.glyphIndexForCharacter(at: charOffset)
            guard glyphIndex < numGlyphs else { continue }

            let lineFragRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            let glyphBaselineOffset = layoutManager.location(forGlyphAt: glyphIndex).y
            let baselineY = (lineFragRect.minY + glyphBaselineOffset + origin.y) - visibleDocRect.minY
            let textTopY = baselineY - resultFont.ascender

            // Skip lines fully outside visible viewport
            if textTopY + resultLineHeight < -10 || textTopY > bounds.height + 10 {
                continue
            }

            let displayText = lineResult.displayString
            let hitRect = NSRect(
                x: 4,
                y: textTopY - 2,
                width: bounds.width - 8,
                height: resultLineHeight + 4
            )
            visibleHitTargets.append((lineIdx, hitRect, displayText))

            let isCopied = (copiedLineIndex == lineIdx)
            let isHovered = (hoveredLineIndex == lineIdx)

            if isCopied {
                let bgColor = NSColor.controlAccentColor.withAlphaComponent(0.16)
                bgColor.setFill()
                NSBezierPath(roundedRect: hitRect, xRadius: 5, yRadius: 5).fill()

                let badgeAttrs: [NSAttributedString.Key: Any] = [
                    .font: badgeFont,
                    .foregroundColor: NSColor.controlAccentColor,
                    .paragraphStyle: paragraphStyle
                ]
                let badgeText = "Скопировано" as NSString
                let badgeSize = badgeText.size(withAttributes: badgeAttrs)
                let drawRect = NSRect(
                    x: leftPadding,
                    y: textTopY + (resultLineHeight - badgeSize.height) / 2,
                    width: availableWidth,
                    height: badgeSize.height + 2
                )
                badgeText.draw(in: drawRect, withAttributes: badgeAttrs)
            } else {
                if isHovered {
                    NSColor.labelColor.withAlphaComponent(0.06).setFill()
                    NSBezierPath(roundedRect: hitRect, xRadius: 5, yRadius: 5).fill()
                }

                let textColor: NSColor = isHovered ? .controlAccentColor : .secondaryLabelColor
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: resultFont,
                    .foregroundColor: textColor,
                    .paragraphStyle: paragraphStyle
                ]
                let drawRect = NSRect(
                    x: leftPadding,
                    y: textTopY,
                    width: availableWidth,
                    height: resultLineHeight + 2
                )
                (displayText as NSString).draw(in: drawRect, withAttributes: attrs)
            }
        }
    }

    /// Binary search in `lineStarts` for the logical line containing `offset`.
    private func lineIndex(containingUTF16Offset offset: Int) -> Int {
        var lo = 0
        var hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= offset {
                lo = mid
            } else {
                hi = mid - 1
            }
        }
        return lo
    }

    // MARK: - VoiceOver Accessibility

    override func accessibilityChildren() -> [Any]? {
        visibleHitTargets.map { target in
            let el = NSAccessibilityElement()
            el.setAccessibilityParent(self)
            el.setAccessibilityRole(.button)
            el.setAccessibilityLabel("Строка \(target.lineIndex + 1): \(target.displayText)")
            el.setAccessibilityHelp("Нажмите, чтобы скопировать значение")
            let windowRect = convert(target.rect, to: nil)
            if let window {
                el.setAccessibilityFrame(window.convertToScreen(windowRect))
            }
            return el
        }
    }
}
