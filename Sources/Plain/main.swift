import AppKit
import Carbon.HIToolbox

private enum DefaultsKey {
    static let autoSize = "autoSize"
    static let fixedFrame = "fixedFrame"
    static let fontSize = "fontSize"
}

final class PlainTextView: NSTextView {
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let shortcutModifiers = modifiers.intersection([.command, .option, .control, .shift])
        guard event.keyCode == UInt16(kVK_Delete),
              shortcutModifiers == .command,
              selectedRange().length == 0,
              deleteEmptyLine(at: selectedRange().location) else {
            super.keyDown(with: event)
            return
        }
    }

    /// Deletes the line break for an empty line, which the standard Command–Delete
    /// behavior leaves untouched. Returns false when the current line is not empty.
    private func deleteEmptyLine(at caret: Int) -> Bool {
        let text = string as NSString
        guard caret <= text.length else { return false }

        var lineStart = 0
        var lineEnd = 0
        var contentsEnd = 0
        text.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: caret, length: 0))
        guard lineStart == contentsEnd else { return false }

        let deletionRange: NSRange
        if lineStart > 0 {
            // Remove the preceding newline. Preserve CRLF as a single logical break.
            let length = lineStart >= 2 && text.character(at: lineStart - 2) == 0x0D
                && text.character(at: lineStart - 1) == 0x0A ? 2 : 1
            deletionRange = NSRange(location: lineStart - length, length: length)
        } else if lineEnd > contentsEnd {
            // The first line has no preceding break, so remove its following break.
            deletionRange = NSRange(location: contentsEnd, length: lineEnd - contentsEnd)
        } else {
            return false
        }

        guard shouldChangeText(in: deletionRange, replacementString: "") else { return true }
        textStorage?.replaceCharacters(in: deletionRange, with: "")
        setSelectedRange(NSRange(location: deletionRange.location, length: 0))
        didChangeText()
        return true
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    private var panel: NSPanel!
    private var scrollView: NSScrollView!
    private var textView: NSTextView!
    private var modeItems: [NSMenuItem] = []
    private var statusItem: NSStatusItem!
    private var showItem: NSMenuItem!
    private var hotKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    private let padding: CGFloat = 18
    private let defaultFontSize: CGFloat = 16
    private let fontSizeRange: ClosedRange<CGFloat> = 10...36

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        buildMenu()
        buildStatusItem()
        buildPanel()
        registerHotKey()
        showPanel()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private func buildPanel() {
        let fixedFrame = savedFixedFrame()
        panel = NSPanel(
            contentRect: fixedFrame ?? NSRect(x: 0, y: 0, width: 440, height: 260),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "plain"
        panel.titleVisibility = .visible
        panel.titlebarAppearsTransparent = false
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .floating
        // Keep the note on the Space where it was opened. In particular, do not
        // carry it into another desktop or over an unrelated full-screen app.
        panel.collectionBehavior = []
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.minSize = NSSize(width: 280, height: 90)
        panel.backgroundColor = .textBackgroundColor
        panel.delegate = self

        scrollView = NSScrollView(frame: panel.contentView!.bounds)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = !isAutoSize
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false

        textView = PlainTextView(frame: scrollView.bounds)
        textView.delegate = self
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = .monospacedSystemFont(ofSize: currentFontSize, weight: .regular)
        textView.textColor = .labelColor
        textView.backgroundColor = .clear
        textView.textContainerInset = NSSize(width: padding, height: padding)
        textView.string = loadNote()
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        scrollView.documentView = textView
        panel.contentView = scrollView

        // Balance the title bar's space above the editor with the same amount of
        // empty space below it, so the text is centered in the complete window.
        let titleHeight = panel.frame.height - panel.contentLayoutRect.height
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: titleHeight, right: 0)

        applySizingMode(animated: false)
        if fixedFrame == nil { panel.center() }
    }

    private func buildMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem(title: "Plain", action: nil, keyEquivalent: "")
        mainMenu.addItem(appItem)
        let appMenu = NSMenu(title: "Plain")
        appMenu.addItem(withTitle: "Hide Plain", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Plain", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        let viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
        mainMenu.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(makeTextSizeItem(title: "Make Text Bigger", action: #selector(increaseTextSize), keyEquivalent: "+"))
        viewMenu.addItem(makeTextSizeItem(title: "Make Text Smaller", action: #selector(decreaseTextSize), keyEquivalent: "-"))
        viewItem.submenu = viewMenu

        let windowItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(makeCloseWindowItem())
        windowMenu.addItem(.separator())
        let modeItem = makeSizingModeItem(keyEquivalent: ",")
        windowMenu.addItem(modeItem)
        windowItem.submenu = windowMenu
        NSApp.mainMenu = mainMenu
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "Plain")
            button.toolTip = "Plain"
        }

        let menu = NSMenu(title: "Plain")
        showItem = NSMenuItem(title: "Show Plain", action: #selector(showPanel), keyEquivalent: " ")
        showItem.target = self
        showItem.keyEquivalentModifierMask = [.option]
        menu.addItem(showItem)
        menu.addItem(makeCloseWindowItem())
        menu.addItem(.separator())
        menu.addItem(makeSizingModeItem(keyEquivalent: ","))
        let textSizeItem = NSMenuItem(title: "Text Size", action: nil, keyEquivalent: "")
        let textSizeMenu = NSMenu(title: "Text Size")
        textSizeMenu.addItem(makeTextSizeItem(title: "Increase", action: #selector(increaseTextSize), keyEquivalent: "+"))
        textSizeMenu.addItem(makeTextSizeItem(title: "Decrease", action: #selector(decreaseTextSize), keyEquivalent: "-"))
        textSizeItem.submenu = textSizeMenu
        menu.addItem(textSizeItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit Plain", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quitItem.target = NSApp
        menu.addItem(quitItem)
        statusItem.menu = menu
    }

    private func makeSizingModeItem(keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: "Auto-size Window", action: #selector(toggleSizingMode), keyEquivalent: keyEquivalent)
        item.target = self
        if !keyEquivalent.isEmpty { item.keyEquivalentModifierMask = [.command] }
        item.state = isAutoSize ? .on : .off
        modeItems.append(item)
        return item
    }

    private func makeCloseWindowItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Close Window", action: #selector(closeWindow), keyEquivalent: "w")
        item.target = self
        item.keyEquivalentModifierMask = [.command]
        return item
    }

    private func makeTextSizeItem(title: String, action: Selector, keyEquivalent: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        item.keyEquivalentModifierMask = [.command]
        return item
    }

    private var currentFontSize: CGFloat {
        let storedSize = UserDefaults.standard.double(forKey: DefaultsKey.fontSize)
        return storedSize > 0 ? CGFloat(storedSize) : defaultFontSize
    }

    @objc private func increaseTextSize() {
        setTextSize(min(currentFontSize + 2, fontSizeRange.upperBound))
    }

    @objc private func decreaseTextSize() {
        setTextSize(max(currentFontSize - 2, fontSizeRange.lowerBound))
    }

    private func setTextSize(_ size: CGFloat) {
        guard size != currentFontSize else { return }
        UserDefaults.standard.set(Double(size), forKey: DefaultsKey.fontSize)
        textView.font = .monospacedSystemFont(ofSize: size, weight: .regular)
        if isAutoSize { resizeToFit(animated: false) }
    }

    private var isAutoSize: Bool {
        if UserDefaults.standard.object(forKey: DefaultsKey.autoSize) == nil { return true }
        return UserDefaults.standard.bool(forKey: DefaultsKey.autoSize)
    }

    @objc private func toggleSizingMode() {
        UserDefaults.standard.set(!isAutoSize, forKey: DefaultsKey.autoSize)
        modeItems.forEach { $0.state = isAutoSize ? .on : .off }
        applySizingMode(animated: true)
    }

    @objc private func closeWindow() {
        panel.performClose(nil)
    }

    private func applySizingMode(animated: Bool) {
        scrollView.hasVerticalScroller = !isAutoSize
        // Keep resize handles available in both modes. Beginning a manual resize
        // changes auto-size into fixed/scrolling mode (see windowWillStartLiveResize).
        panel.styleMask = [.titled, .closable, .resizable]
        if isAutoSize {
            resizeToFit(animated: animated)
        } else if let frame = savedFixedFrame() {
            panel.setFrame(frame, display: true, animate: animated)
        }
    }

    func textDidChange(_ notification: Notification) {
        saveNote()
        if isAutoSize { resizeToFit(animated: false) }
    }

    private var noteURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Plain", isDirectory: true).appendingPathComponent("note.txt")
    }

    private func loadNote() -> String {
        (try? String(contentsOf: noteURL, encoding: .utf8)) ?? ""
    }

    private func saveNote() {
        let note = textView.string
        let url = noteURL
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try note.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSLog("Plain could not save the note: %@", error.localizedDescription)
        }
    }

    private func resizeToFit(animated: Bool) {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let available = screen.visibleFrame
        let layout = textView.layoutManager!
        layout.ensureLayout(for: textView.textContainer!)
        let contentHeight = layout.usedRect(for: textView.textContainer!).height + padding * 2
        let titleHeight = panel.frame.height - panel.contentLayoutRect.height
        let bottomCompensation = scrollView.contentInsets.bottom
        let desiredHeight = min(max(contentHeight + titleHeight + bottomCompensation, 90), available.height * 0.8)
        var frame = panel.frame
        let top = frame.maxY
        frame.size.height = desiredHeight
        frame.origin.y = max(available.minY, top - desiredHeight)
        panel.setFrame(frame, display: true, animate: animated)
        scrollView.hasVerticalScroller = contentHeight + titleHeight + bottomCompensation > desiredHeight
    }

    private func savedFixedFrame() -> NSRect? {
        guard let value = UserDefaults.standard.string(forKey: DefaultsKey.fixedFrame) else { return nil }
        var rect = NSRectFromString(value)
        guard rect.width > 0 && rect.height > 0 else { return nil }
        guard !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(rect) }),
              let screen = NSScreen.main else { return rect }

        // Recover a window saved on a display that is no longer connected.
        let visible = screen.visibleFrame
        rect.size.width = min(rect.width, visible.width)
        rect.size.height = min(rect.height, visible.height)
        rect.origin.x = visible.midX - rect.width / 2
        rect.origin.y = visible.midY - rect.height / 2
        return rect
    }

    private func registerHotKey() {
        let signature = OSType(0x504C414E) // PLAN
        let id = EventHotKeyID(signature: signature, id: 1)
        let registrationStatus = RegisterEventHotKey(
            UInt32(kVK_Space),
            UInt32(optionKey),
            id,
            GetApplicationEventTarget(),
            0,
            &hotKey
        )
        guard registrationStatus == noErr else {
            reportHotKeyFailure()
            return
        }

        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let handlerStatus = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
            Task { @MainActor in delegate.togglePanel() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &hotKeyHandler)

        guard handlerStatus == noErr else {
            if let hotKey { UnregisterEventHotKey(hotKey) }
            hotKey = nil
            reportHotKeyFailure()
            return
        }
    }

    private func reportHotKeyFailure() {
        showItem.keyEquivalent = ""
        showItem.keyEquivalentModifierMask = []
        showItem.title = "Show Plain (Shortcut Unavailable)"

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Option–Space is unavailable"
        alert.informativeText = "Another app or macOS is already using this shortcut. You can still open Plain from its menu bar icon."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    @objc private func togglePanel() {
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            showPanel()
        }
    }

    @objc private func showPanel() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
    }
}

extension AppDelegate: NSWindowDelegate {
    func windowWillStartLiveResize(_ notification: Notification) {
        guard isAutoSize else { return }
        UserDefaults.standard.set(false, forKey: DefaultsKey.autoSize)
        modeItems.forEach { $0.state = .off }
        scrollView.hasVerticalScroller = true
    }

    func windowDidResize(_ notification: Notification) {
        saveFixedFrameIfNeeded()
    }

    func windowDidMove(_ notification: Notification) {
        saveFixedFrameIfNeeded()
    }

    private func saveFixedFrameIfNeeded() {
        if !isAutoSize { UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: DefaultsKey.fixedFrame) }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
