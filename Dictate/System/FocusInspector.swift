#if !APP_STORE
import AppKit
import ApplicationServices

/// Uses the Accessibility API to find out whether a text field has focus.
///
/// Every read runs off the main actor under one overall deadline: an app
/// that is slow to answer (Electron, a busy browser) can hold each call for
/// the whole messaging timeout, and the reads sit right before the paste.
final class FocusInspector: FocusInspecting, FieldReading, FrontPageReading {
    private var electronEnabledPIDs: Set<pid_t> = []

    /// Also turns on the accessibility tree of Electron apps (VS Code, Slack…),
    /// which they only build on request; it is ready by the time `fn` is released.
    func frontmostBundleID() -> String? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        enableManualAccessibility(for: app.processIdentifier)
        return app.bundleIdentifier
    }

    func frontmostAppName() -> String? {
        NSWorkspace.shared.frontmostApplication?.localizedName
    }

    func hasEditableFocus() async -> Bool {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return false }
        return await AXReader.read { $0.hasEditableFocus(pid: pid) }
    }

    func fieldContext(maxLength: Int) async -> FieldContext {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return FieldContext() }
        return await AXReader.read { $0.fieldContext(pid: pid, maxLength: maxLength) }
    }

    func focusedField() async -> (any ReadableField)? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
            let focused = await AXReader.read({ ax in
                ax.focusedElement(pid: pid).flatMap { ax.isSecure($0) ? nil : AXElement($0) }
            })
        else { return nil }
        return AccessibilityField(element: focused)
    }

    /// Only for a browser: any other app in front costs nothing.
    func frontPage() async -> FrontPage? {
        guard let app = NSWorkspace.shared.frontmostApplication, MeetCall.isBrowser(app.bundleIdentifier) else { return nil }
        let pid = app.processIdentifier
        var page = await AXReader.read { $0.frontPage(pid: pid) }
        page.bundleID = app.bundleIdentifier
        return page
    }

    /// Off the main actor and not awaited: the app builds its tree in the background.
    private func enableManualAccessibility(for pid: pid_t) {
        guard !electronEnabledPIDs.contains(pid) else { return }
        electronEnabledPIDs.insert(pid)
        Task.detached(priority: .userInitiated) {
            let element = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(element, AXReader.defaultMessagingTimeout)
            AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
    }
}

/// An accessibility element handed from one thread to another. Each read
/// uses it from one thread at a time, which the AX API allows.
nonisolated struct AXElement: @unchecked Sendable {
    let element: AXUIElement
    init(_ element: AXUIElement) { self.element = element }
}

/// Accessibility reads, optionally capped by a deadline. Not shared between
/// threads: each read builds its own.
nonisolated final class AXReader {
    /// How long one call may wait for an app, in seconds: the system's 6 s
    /// would hold a dictation for an app that is busy.
    static let defaultMessagingTimeout: Float = 0.5

    private let messagingTimeout: Float
    /// Web pages nest deeply; past this, the focused element is not in a page.
    private static let maxWebAreaDepth = 60

    /// The overall time one read may take, whatever the number of calls: a
    /// busy app would otherwise block for the default 6 s per call.
    static let readBudget = Duration.seconds(1)

    private var deadline: ContinuousClock.Instant?

    init(deadline: ContinuousClock.Instant? = nil, messagingTimeout: Float = AXReader.defaultMessagingTimeout) {
        self.deadline = deadline
        self.messagingTimeout = messagingTimeout
    }

    /// The app's focused window.
    func focusedWindow(pid: pid_t) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeout)
        return copyElement(appElement, kAXFocusedWindowAttribute)
    }

    /// Reads position and size in a single AX IPC round trip.
    func frame(of element: AXUIElement) -> (CGPoint, CGSize)? {
        let values = copyValues(element, [kAXPositionAttribute, kAXSizeAttribute])
        guard let position = decodePoint(values[kAXPositionAttribute]),
            let size = decodeSize(values[kAXSizeAttribute])
        else { return nil }
        return (position, size)
    }

    private func decodePoint(_ value: CFTypeRef?) -> CGPoint? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    private func decodeSize(_ value: CFTypeRef?) -> CGSize? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }

    private func decodeRange(_ value: CFTypeRef?) -> CFRange? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
    }

    /// Runs `body` off the main actor with a reader capped by `budget`.
    @concurrent
    static func read<T: Sendable>(budget: Duration = readBudget, _ body: @Sendable (AXReader) -> T) async -> T {
        body(AXReader(deadline: .now + budget))
    }

    private static let textRoles: Set<String> = [
        kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField",
    ]
    private static let webAreaRole = "AXWebArea"
    private static let selectedTextMarkerRange = "AXSelectedTextMarkerRange"

    func hasEditableFocus(pid: pid_t) -> Bool {
        guard let focused = focusedElement(pid: pid) else { return false }
        let attrs = copyValues(focused, [kAXRoleAttribute, kAXSelectedTextRangeAttribute, Self.selectedTextMarkerRange])
        let role = attrs[kAXRoleAttribute] as? String
        if let role, Self.textRoles.contains(role) {
            return true
        }
        // Rich editors and web `contenteditable` expose a selection and a settable value.
        let settable = isSettable(focused, kAXValueAttribute)
        let hasSelection =
            attrs[kAXSelectedTextRangeAttribute] != nil
            // A page edited as a whole (Mail's message body) is focused as its web
            // area, which only exposes text markers; its value is settable when editable.
            || (role == Self.webAreaRole && attrs[Self.selectedTextMarkerRange] != nil)
        let editable = hasSelection && settable
        if !editable {
            Log.dictation.notice(
                "no editable focus: role \(role ?? "none", privacy: .public), selection \(hasSelection), settable \(settable), in time \(self.isWithinBudget())"
            )
        }
        return editable
    }

    func fieldContext(pid: pid_t, maxLength: Int) -> FieldContext {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeout)
        let appAttrs = copyValues(appElement, [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute])
        let window = adoptElement(appAttrs[kAXFocusedWindowAttribute])
        let focused = adoptElement(appAttrs[kAXFocusedUIElementAttribute])

        var field = FieldContext()
        let windowAttrs = window.map { copyValues($0, [kAXTitleAttribute, kAXDocumentAttribute]) } ?? [:]
        field.windowTitle = nonEmpty(windowAttrs[kAXTitleAttribute] as? String)
        if let focused {
            let focusedAttrs = copyValues(
                focused,
                [
                    kAXSubroleAttribute, kAXRoleAttribute, kAXSelectedTextRangeAttribute, kAXNumberOfCharactersAttribute,
                    kAXPlaceholderValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute, kAXTitleUIElementAttribute,
                ]
            )
            let secure = kAXSecureTextFieldSubrole as String
            let isSecureField =
                (focusedAttrs[kAXSubroleAttribute] as? String) == secure
                || (focusedAttrs[kAXRoleAttribute] as? String) == secure
            if !isSecureField {
                var cachedValue: NSString?
                var didReadValue = false
                let wholeValue = { () -> NSString? in
                    if !didReadValue {
                        didReadValue = true
                        cachedValue = self.copyString(focused, kAXValueAttribute) as NSString?
                    }
                    return cachedValue
                }
                if let selection = decodeRange(focusedAttrs[kAXSelectedTextRangeAttribute]) {
                    let charCount = focusedAttrs[kAXNumberOfCharactersAttribute] as? Int
                    field.precedingText = precedingText(focused, selection: selection, maxLength: maxLength, wholeValue: wholeValue)
                    field.followingText = followingText(focused, selection: selection, charCount: charCount, maxLength: maxLength, wholeValue: wholeValue)
                }
                field.fieldLabel = label(from: focusedAttrs)
            }
        }
        field.webHost = webHost(focused: focused, document: windowAttrs[kAXDocumentAttribute])
        return field
    }

    /// The focused window's title and its page's URL, when exposed.
    func frontPage(pid: pid_t) -> FrontPage {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeout)
        let window = copyElement(appElement, kAXFocusedWindowAttribute)
        let focused = copyElement(appElement, kAXFocusedUIElementAttribute)
        return FrontPage(
            title: window.flatMap { nonEmpty(copyString($0, kAXTitleAttribute)) },
            url: pageURL(focused: focused, document: window.flatMap { copyValue($0, kAXDocumentAttribute) })
        )
    }

    func focusedElement(pid: pid_t) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeout)
        return copyElement(appElement, kAXFocusedUIElementAttribute)
    }

    private func precedingText(
        _ element: AXUIElement, selection: CFRange, maxLength: Int, wholeValue: () -> NSString?
    ) -> String? {
        guard selection.location > 0 else { return nil }
        let start = max(0, selection.location - maxLength)
        return string(element, in: CFRange(location: start, length: selection.location - start), wholeValue: wholeValue)
    }

    /// The text after the selection, which the dictation will replace.
    private func followingText(
        _ element: AXUIElement, selection: CFRange, charCount: Int?, maxLength: Int, wholeValue: () -> NSString?
    ) -> String? {
        let start = selection.location + max(0, selection.length)
        if let total = charCount {
            guard start < total else { return nil }
            return string(element, in: CFRange(location: start, length: min(maxLength, total - start)), wholeValue: wholeValue)
        }
        // Without a length, only the whole value tells where the text ends.
        guard let value = wholeValue(), start < value.length else { return nil }
        return value.substring(with: NSRange(location: start, length: min(maxLength, value.length - start)))
    }

    private func string(_ element: AXUIElement, in range: CFRange, wholeValue: () -> NSString?) -> String? {
        var range = range
        // Asking for the range only avoids copying a whole document (Xcode, Notes).
        if let rangeArgument = AXValueCreate(.cfRange, &range), isWithinBudget() {
            var value: CFTypeRef?
            let result = AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, rangeArgument, &value
            )
            noteTimeout(result)
            if result == .success, let text = value as? String {
                return text
            }
        }
        // AX ranges count UTF-16 units, like NSString.
        guard let value = wholeValue(),
            range.location + range.length <= value.length
        else { return nil }
        return value.substring(with: NSRange(location: range.location, length: range.length))
    }

    /// What the field is for: its placeholder, its accessibility label, or the label next to it.
    private func label(from attributes: [String: CFTypeRef]) -> String? {
        for attribute in [kAXPlaceholderValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute] {
            if let label = nonEmpty(attributes[attribute] as? String) { return label }
        }
        guard let titleElement = adoptElement(attributes[kAXTitleUIElementAttribute]) else { return nil }
        let titleAttrs = copyValues(titleElement, [kAXValueAttribute, kAXTitleAttribute])
        return nonEmpty(titleAttrs[kAXValueAttribute] as? String) ?? nonEmpty(titleAttrs[kAXTitleAttribute] as? String)
    }

    /// The host of the page in a browser (or an Electron app). Safari exposes the
    /// page as the window's document; Chromium and Firefox only on the web area
    /// holding the focus, whose outermost one is the tab (inner ones are iframes).
    private func webHost(focused: AXUIElement?, document: CFTypeRef?) -> String? {
        pageURL(focused: focused, document: document).flatMap(FieldContext.webHost(of:))
    }

    private func pageURL(focused: AXUIElement?, document: CFTypeRef?) -> URL? {
        if let url = url(document), FieldContext.webHost(of: url) != nil {
            return url
        }
        var pageURL: URL?
        var element = focused
        for _ in 0..<Self.maxWebAreaDepth {
            guard let current = element else { break }
            let attrs = copyValues(current, [kAXRoleAttribute, kAXParentAttribute, kAXURLAttribute])
            let role = attrs[kAXRoleAttribute] as? String
            if role == kAXWindowRole || role == kAXApplicationRole { break }
            if role == Self.webAreaRole, let url = url(attrs[kAXURLAttribute]) {
                pageURL = url
            }
            element = adoptElement(attrs[kAXParentAttribute])
        }
        return pageURL
    }

    private func url(_ value: CFTypeRef?) -> URL? {
        if let url = value as? URL { return url }
        if let string = value as? String { return URL(string: string) }
        return nil
    }

    private func nonEmpty(_ string: String?) -> String? {
        guard let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    func isSecure(_ element: AXUIElement) -> Bool {
        let secure = kAXSecureTextFieldSubrole as String
        let attrs = copyValues(element, [kAXSubroleAttribute, kAXRoleAttribute])
        return (attrs[kAXSubroleAttribute] as? String) == secure || (attrs[kAXRoleAttribute] as? String) == secure
    }

    private func isWithinBudget() -> Bool {
        deadline.map { ContinuousClock.now < $0 } ?? true
    }

    /// An app that let one call time out is busy: skip the remaining reads.
    private func noteTimeout(_ result: AXError) {
        if result == .cannotComplete, deadline != nil { deadline = .now }
    }

    private func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        guard isWithinBudget() else { return false }
        var settable: DarwinBoolean = false
        noteTimeout(AXUIElementIsAttributeSettable(element, attribute as CFString, &settable))
        return settable.boolValue
    }

    /// Fetches multiple attributes in one Mach IPC round trip, falling back to
    /// individual reads only if the target rejects batching.
    func copyValues(_ element: AXUIElement, _ attributes: [String]) -> [String: CFTypeRef] {
        guard isWithinBudget(), !attributes.isEmpty else { return [:] }
        var rawValues: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &rawValues)
        noteTimeout(result)
        if result == .success, let array = rawValues as? [AnyObject], array.count == attributes.count {
            var values: [String: CFTypeRef] = [:]
            values.reserveCapacity(attributes.count)
            for (attribute, item) in zip(attributes, array) {
                if CFGetTypeID(item) == AXValueGetTypeID(), AXValueGetType(item as! AXValue) == .axError {
                    continue
                }
                values[attribute] = item
            }
            return values
        }
        guard result != .cannotComplete else { return [:] }
        var fallback: [String: CFTypeRef] = [:]
        for attribute in attributes {
            if let value = copyValue(element, attribute) { fallback[attribute] = value }
        }
        return fallback
    }

    func copyValue(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        guard isWithinBudget() else { return nil }
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        noteTimeout(result)
        return result == .success ? value : nil
    }

    private func adoptElement(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let child = value as! AXUIElement
        // The timeout is per element, not inherited from the app element.
        AXUIElementSetMessagingTimeout(child, messagingTimeout)
        return child
    }

    private func copyElement(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        adoptElement(copyValue(element, attribute))
    }

    func copyString(_ element: AXUIElement, _ attribute: String) -> String? {
        copyValue(element, attribute) as? String
    }
}

/// A text field held by its accessibility element, so that it can be read
/// again after the user moved to another field or app.
private final class AccessibilityField: ReadableField {
    /// Beyond this, the field is a document rather than a message: not worth copying.
    private nonisolated static let maxLength = 200_000

    private let element: AXElement

    init(element: AXElement) {
        self.element = element
    }

    func snapshot() async -> FieldSnapshot? {
        await AXReader.read { [element] ax in Self.snapshot(element.element, ax) }
    }

    private nonisolated static func snapshot(_ element: AXUIElement, _ ax: AXReader) -> FieldSnapshot? {
        guard !ax.isSecure(element) else { return nil }
        // The length first: a document's whole text (Xcode, Notes) is not
        // worth copying, and the field is read twice per dictation.
        let count = ax.copyValue(element, kAXNumberOfCharactersAttribute) as? Int
        guard count.map({ $0 <= maxLength }) ?? true,
            let text = ax.copyString(element, kAXValueAttribute)
        else { return nil }
        let length = (text as NSString).length
        // Not every app reports the length: the copy is checked too.
        guard length <= maxLength else { return nil }
        // Without a selection, assume the caret sits at the end, where a paste usually lands.
        var selection = CFRange(location: length, length: 0)
        if let value = ax.copyValue(element, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() {
            AXValueGetValue(value as! AXValue, .cfRange, &selection)
        }
        return FieldSnapshot(text: text, selection: NSRange(location: selection.location, length: selection.length))
    }
}
#endif
