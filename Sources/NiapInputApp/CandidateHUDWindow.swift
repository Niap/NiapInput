import Cocoa
import NiapCore

/// Sleek native macOS floating HUD showing Chinese sentence buffer, Pinyin candidates, and live English preview.
final class CandidateHUDWindow: NSPanel {
    static let shared = CandidateHUDWindow()

    var onCandidateClicked: ((Int) -> Void)?

    private let visualEffect = NSVisualEffectView()
    private let rootStack = NSStackView()

    // Header row
    private let headerRow = NSStackView()
    private let modeBadge = NSTextField(labelWithString: "中→英")
    private let sentenceLabel = NSTextField(wrappingLabelWithString: "")
    private let styleBadge = NSTextField(labelWithString: "")

    // Candidate row
    private let candidateDivider = NSBox()
    private let candidateRow = NSStackView()

    // Live English Preview box
    private let previewContainer = NSView()
    private let previewStack = NSStackView()
    private let previewHeaderRow = NSStackView()
    private let previewArrowLabel = NSTextField(labelWithString: "→")
    private let previewSpinner = NSProgressIndicator()
    private let englishLabel = NSTextField(wrappingLabelWithString: "")
    private let footerHintLabel = NSTextField(labelWithString: "⏎ 上屏英文   ⇧⏎ 上屏中文   Esc 清除")

    private let maxPanelWidth: CGFloat = 480
    private let minPanelWidth: CGFloat = 240

    private init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 80),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )

        self.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) + 2)
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.ignoresMouseEvents = false
        self.hidesOnDeactivate = false
        self.isReleasedWhenClosed = false

        setupViews()
    }

    private func setupViews() {
        visualEffect.material = .hudWindow
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = 12
        visualEffect.layer?.masksToBounds = true
        visualEffect.layer?.borderWidth = 0.75
        visualEffect.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        visualEffect.translatesAutoresizingMaskIntoConstraints = false

        self.contentView = visualEffect

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 8
        rootStack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        visualEffect.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: visualEffect.topAnchor),
            rootStack.leadingAnchor.constraint(equalTo: visualEffect.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: visualEffect.trailingAnchor),
            rootStack.bottomAnchor.constraint(equalTo: visualEffect.bottomAnchor),
            rootStack.widthAnchor.constraint(greaterThanOrEqualToConstant: minPanelWidth),
            rootStack.widthAnchor.constraint(lessThanOrEqualToConstant: maxPanelWidth),
        ])

        // 1. Header row
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        modeBadge.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        modeBadge.textColor = .white
        modeBadge.alignment = .center
        modeBadge.wantsLayer = true
        modeBadge.layer?.cornerRadius = 5
        modeBadge.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        modeBadge.translatesAutoresizingMaskIntoConstraints = false
        modeBadge.setContentHuggingPriority(.required, for: .horizontal)
        modeBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        let badgeWrapper = NSView()
        badgeWrapper.wantsLayer = true
        badgeWrapper.layer?.cornerRadius = 5
        badgeWrapper.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        badgeWrapper.translatesAutoresizingMaskIntoConstraints = false
        modeBadge.layer?.backgroundColor = nil
        badgeWrapper.addSubview(modeBadge)
        NSLayoutConstraint.activate([
            modeBadge.topAnchor.constraint(equalTo: badgeWrapper.topAnchor, constant: 2),
            modeBadge.bottomAnchor.constraint(equalTo: badgeWrapper.bottomAnchor, constant: -2),
            modeBadge.leadingAnchor.constraint(equalTo: badgeWrapper.leadingAnchor, constant: 6),
            modeBadge.trailingAnchor.constraint(equalTo: badgeWrapper.trailingAnchor, constant: -6),
        ])

        sentenceLabel.font = NSFont.systemFont(ofSize: 15, weight: .medium)
        sentenceLabel.textColor = .labelColor
        sentenceLabel.maximumNumberOfLines = 3
        sentenceLabel.lineBreakMode = .byWordWrapping
        sentenceLabel.preferredMaxLayoutWidth = maxPanelWidth - 110
        sentenceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        styleBadge.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        styleBadge.textColor = .secondaryLabelColor
        styleBadge.setContentHuggingPriority(.required, for: .horizontal)
        styleBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        headerRow.addArrangedSubview(badgeWrapper)
        headerRow.addArrangedSubview(sentenceLabel)
        headerRow.addArrangedSubview(styleBadge)
        rootStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor, constant: -24).isActive = true

        // 2. Candidate divider & row
        candidateDivider.boxType = .separator
        candidateDivider.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(candidateDivider)
        candidateDivider.widthAnchor.constraint(equalTo: rootStack.widthAnchor, constant: -24).isActive = true

        candidateRow.orientation = .horizontal
        candidateRow.alignment = .centerY
        candidateRow.spacing = 4
        candidateRow.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(candidateRow)

        // 3. Live English Preview box
        previewContainer.wantsLayer = true
        previewContainer.layer?.cornerRadius = 8
        previewContainer.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
        previewContainer.translatesAutoresizingMaskIntoConstraints = false

        previewStack.orientation = .vertical
        previewStack.alignment = .leading
        previewStack.spacing = 4
        previewStack.edgeInsets = NSEdgeInsets(top: 7, left: 9, bottom: 7, right: 9)
        previewStack.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.addSubview(previewStack)

        NSLayoutConstraint.activate([
            previewStack.topAnchor.constraint(equalTo: previewContainer.topAnchor),
            previewStack.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
            previewStack.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor),
            previewStack.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor),
        ])

        previewHeaderRow.orientation = .horizontal
        previewHeaderRow.alignment = .firstBaseline
        previewHeaderRow.spacing = 6
        previewHeaderRow.translatesAutoresizingMaskIntoConstraints = false

        previewArrowLabel.font = NSFont.systemFont(ofSize: 14, weight: .bold)
        previewArrowLabel.textColor = .controlAccentColor
        previewArrowLabel.setContentHuggingPriority(.required, for: .horizontal)

        previewSpinner.style = .spinning
        previewSpinner.controlSize = .small
        previewSpinner.isDisplayedWhenStopped = false
        previewSpinner.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            previewSpinner.widthAnchor.constraint(equalToConstant: 12),
            previewSpinner.heightAnchor.constraint(equalToConstant: 12),
        ])

        englishLabel.font = NSFont.systemFont(ofSize: 14.5, weight: .medium)
        englishLabel.textColor = .labelColor
        englishLabel.maximumNumberOfLines = 5
        englishLabel.lineBreakMode = .byWordWrapping
        englishLabel.preferredMaxLayoutWidth = maxPanelWidth - 62

        previewHeaderRow.addArrangedSubview(previewArrowLabel)
        previewHeaderRow.addArrangedSubview(previewSpinner)
        previewHeaderRow.addArrangedSubview(englishLabel)

        footerHintLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        footerHintLabel.textColor = .tertiaryLabelColor

        previewStack.addArrangedSubview(previewHeaderRow)
        previewStack.addArrangedSubview(footerHintLabel)

        rootStack.addArrangedSubview(previewContainer)
        previewContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor, constant: -24).isActive = true
    }

    func update(state: HUDState, anchorRect: NSRect) {
        guard state.isVisible else {
            orderOut(nil)
            return
        }

        // Update badge & style
        if state.mode == .zhToEn {
            if state.isInlineEnglish {
                modeBadge.stringValue = state.inlineEnglishMode == .manual ? "中→英 · EN" : "中→英 · 词"
                modeBadge.superview?.layer?.backgroundColor = NSColor.systemTeal.cgColor
            } else {
                modeBadge.stringValue = state.mode.shortBadge
                modeBadge.superview?.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            }
            styleBadge.stringValue = state.style.displayNameZh
            styleBadge.isHidden = false
        } else {
            modeBadge.stringValue = state.mode.shortBadge
            modeBadge.superview?.layer?.backgroundColor = NSColor.systemGray.cgColor
            styleBadge.isHidden = true
        }

        // Dynamic contextual footer hint
        if state.inlineEnglishMode == .manual {
            footerHintLabel.stringValue = "Shift 切回拼音   ⏎ 上屏英文   ⇧⏎ 上屏原文"
        } else if state.inlineEnglishMode == .autoWord {
            footerHintLabel.stringValue = "Space 结束英文词   ⏎ 上屏英文   ⇧⏎ 上屏原文"
        } else if !state.candidates.isEmpty {
            footerHintLabel.stringValue = "⇧Space 原样英文   ⏎ 上屏英文   ⇧⏎ 上屏中文"
        } else {
            footerHintLabel.stringValue = "Shift 句内英文   ⏎ 上屏英文   ⇧⏎ 上屏中文"
        }

        // Build attributed Chinese + active Pinyin header
        let attr = NSMutableAttributedString()
        if !state.sentenceBuffer.isEmpty {
            attr.append(NSAttributedString(
                string: state.sentenceBuffer,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 15, weight: .medium),
                    .foregroundColor: NSColor.labelColor
                ]
            ))
        }
        if !state.activePinyinPreedit.isEmpty {
            if !state.sentenceBuffer.isEmpty {
                attr.append(NSAttributedString(string: " "))
            }
            attr.append(NSAttributedString(
                string: state.activePinyinPreedit,
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular),
                    .foregroundColor: NSColor.controlAccentColor
                ]
            ))
        }
        sentenceLabel.attributedStringValue = attr

        // Update Pinyin candidate pills
        let hasCandidates = !state.candidates.isEmpty
        candidateDivider.isHidden = !hasCandidates
        candidateRow.isHidden = !hasCandidates

        for view in candidateRow.arrangedSubviews {
            candidateRow.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        if hasCandidates {
            for (idx, cand) in state.candidates.prefix(7).enumerated() {
                let btn = makeCandidateButton(index: idx, item: cand, highlighted: idx == state.highlightedIndex)
                candidateRow.addArrangedSubview(btn)
            }
            if state.pageNo > 0 || !state.isLastPage {
                let pageLabel = NSTextField(labelWithString: state.isLastPage ? "‹" : (state.pageNo > 0 ? "‹›" : "›"))
                pageLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
                pageLabel.textColor = .tertiaryLabelColor
                candidateRow.addArrangedSubview(pageLabel)
            }
        }

        // Update Live English Preview box (only in ZH->EN mode when effectiveChinese is non-empty)
        let showPreview = (state.mode == .zhToEn) && !state.effectiveChinese.isEmpty
        previewContainer.isHidden = !showPreview

        if showPreview {
            switch state.translationStatus {
            case .idle:
                previewSpinner.stopAnimation(nil)
                previewArrowLabel.isHidden = false
                if !state.englishPreview.isEmpty {
                    englishLabel.stringValue = state.englishPreview
                    englishLabel.textColor = .secondaryLabelColor
                } else {
                    englishLabel.stringValue = "…"
                    englishLabel.textColor = .tertiaryLabelColor
                }
            case .translating:
                previewArrowLabel.isHidden = true
                previewSpinner.startAnimation(nil)
                if state.pendingCommit {
                    englishLabel.stringValue = "正在翻译并上屏…"
                    englishLabel.textColor = .controlAccentColor
                } else if !state.englishPreview.isEmpty {
                    englishLabel.stringValue = state.englishPreview
                    englishLabel.textColor = .secondaryLabelColor
                } else {
                    englishLabel.stringValue = "翻译中…"
                    englishLabel.textColor = .secondaryLabelColor
                }
            case .ready:
                previewSpinner.stopAnimation(nil)
                previewArrowLabel.isHidden = false
                englishLabel.stringValue = state.englishPreview
                englishLabel.textColor = .labelColor
            case .error(let msg):
                previewSpinner.stopAnimation(nil)
                previewArrowLabel.isHidden = false
                englishLabel.stringValue = msg
                englishLabel.textColor = .systemOrange
            }
        }

        // Resize to fit content tightly and position cleanly near cursor
        visualEffect.layoutSubtreeIfNeeded()
        let fitting = visualEffect.fittingSize
        let width = min(max(fitting.width, minPanelWidth), maxPanelWidth)
        let height = max(fitting.height, 36)

        let origin = computeOrigin(panelSize: NSSize(width: width, height: height), anchorRect: anchorRect)
        setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
        orderFrontRegardless()
    }

    private func makeCandidateButton(index: Int, item: RimeCandidateItem, highlighted: Bool) -> NSButton {
        let btn = NSButton()
        btn.isBordered = false
        btn.bezelStyle = .inline
        btn.tag = index
        btn.target = self
        btn.action = #selector(candidateClicked(_:))
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 6

        let titleColor: NSColor = highlighted ? .white : .labelColor
        let numColor: NSColor = highlighted ? NSColor.white.withAlphaComponent(0.85) : .secondaryLabelColor

        let attr = NSMutableAttributedString(
            string: "\(index + 1). ",
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: numColor]
        )
        attr.append(NSAttributedString(
            string: item.text,
            attributes: [.font: NSFont.systemFont(ofSize: 13.5, weight: highlighted ? .semibold : .regular), .foregroundColor: titleColor]
        ))
        btn.attributedTitle = attr
        btn.layer?.backgroundColor = highlighted ? NSColor.controlAccentColor.cgColor : NSColor.clear.cgColor
        btn.contentTintColor = titleColor
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setContentHuggingPriority(.required, for: .horizontal)

        // Exact pixel width based on measured attributed string + crisp horizontal padding
        let measuredWidth = ceil(attr.size().width) + 16
        btn.alignment = .center
        NSLayoutConstraint.activate([
            btn.heightAnchor.constraint(equalToConstant: 24),
            btn.widthAnchor.constraint(equalToConstant: max(measuredWidth, 36))
        ])
        return btn
    }

    @objc private func candidateClicked(_ sender: NSButton) {
        onCandidateClicked?(sender.tag)
    }

    private func computeOrigin(panelSize: NSSize, anchorRect: NSRect) -> NSPoint {
        let screens = NSScreen.screens
        let targetScreen = screens.first(where: { $0.frame.contains(anchorRect.origin) }) ?? NSScreen.main ?? screens.first
        let visible = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let gap: CGFloat = 6
        var x = anchorRect.origin.x
        var y = anchorRect.origin.y - panelSize.height - gap

        // If cursor rect is zero (some apps fail to report caret), center-lower on active screen
        if anchorRect.origin == .zero && anchorRect.size == .zero {
            x = visible.midX - panelSize.width / 2
            y = visible.midY - panelSize.height / 2
        }

        // Flip above cursor if panel would clip below screen
        if y < visible.minY + 8 {
            y = anchorRect.origin.y + max(anchorRect.height, 22) + gap
        }
        // Clamp vertically
        y = min(max(y, visible.minY + 8), visible.maxY - panelSize.height - 8)
        // Clamp horizontally
        x = min(max(x, visible.minX + 8), visible.maxX - panelSize.width - 8)

        return NSPoint(x: round(x), y: round(y))
    }
}

/// Tiny transient toast when quick-switching mode with Shift tap.
final class ModeToastWindow: NSPanel {
    static let shared = ModeToastWindow()
    private let label = NSTextField(labelWithString: "")
    private var hideWorkItem: DispatchWorkItem?

    private init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 84, height: 30),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)) + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true

        let vfx = NSVisualEffectView()
        vfx.material = .hudWindow
        vfx.blendingMode = .behindWindow
        vfx.state = .active
        vfx.wantsLayer = true
        vfx.layer?.cornerRadius = 8
        vfx.layer?.masksToBounds = true
        contentView = vfx

        label.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        vfx.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: vfx.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: vfx.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: vfx.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(lessThanOrEqualTo: vfx.trailingAnchor, constant: -12),
        ])
    }

    func show(text: String, near anchorRect: NSRect) {
        hideWorkItem?.cancel()
        label.stringValue = text
        let width = max(72, CGFloat(text.count * 16 + 24))
        let height: CGFloat = 30
        let pos: NSPoint
        if anchorRect.origin == .zero && anchorRect.size == .zero {
            let mouse = NSEvent.mouseLocation
            pos = NSPoint(x: mouse.x + 12, y: mouse.y - 36)
        } else {
            pos = NSPoint(x: anchorRect.origin.x, y: anchorRect.origin.y - height - 6)
        }
        setFrame(NSRect(origin: pos, size: NSSize(width: width, height: height)), display: true)
        orderFrontRegardless()

        let item = DispatchWorkItem { [weak self] in
            self?.orderOut(nil)
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: item)
    }
}
