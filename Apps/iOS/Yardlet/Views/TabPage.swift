import SwiftUI
import UIKit
import YardletRemote

struct TabPage: UIViewRepresentable {
    let tabID: String?
    let picture: TaskBrowser.Picture?
    let isDragging: Bool
    let covered: CGFloat
    let label: String
    let tap: (_ x: Double, _ y: Double, _ count: Int) -> Void
    let scroll: (_ x: Double, _ y: Double, _ deltaX: Double, _ deltaY: Double) -> Void
    let mouse: (_ action: String, _ x: Double, _ y: Double) -> Void

    func makeUIView(context: Context) -> TabPageView {
        TabPageView()
    }

    func updateUIView(_ view: TabPageView, context: Context) {
        view.tap = tap
        view.scroll = scroll
        view.mouse = mouse
        view.isDragging = isDragging
        view.accessibilityLabel = label
        view.show(picture, of: tabID)
        view.covered = covered
    }
}

final class TabPageView: UIView, UIGestureRecognizerDelegate {
    var tap: (Double, Double, Int) -> Void = { _, _, _ in }
    var scroll: (Double, Double, Double, Double) -> Void = { _, _, _, _ in }
    var mouse: (String, Double, Double) -> Void = { _, _, _ in }
    var isDragging = false
    var covered: CGFloat = 0 {
        didSet { if covered != oldValue { moveForKeyboard() } }
    }

    private let imageView = UIImageView()
    private var shown: UIImage?
    private var tabID: String?
    private var viewport = CGSize.zero
    private var laidOut = CGSize.zero
    private var scale: CGFloat = 1
    private var offset = CGPoint.zero
    private var shift: CGFloat = 0
    private var tappedAt: CGFloat?
    private var lastTap: (time: CFTimeInterval, point: CGPoint)?
    private var lastPinch: CGPoint?
    private var dragsPage = false
    private var lastMove: CFTimeInterval = 0
    private let pinch: UIPinchGestureRecognizer

    static let maxZoom: CGFloat = 5
    static let keyboardAnchor: CGFloat = 0.35
    static let doubleTapInterval: CFTimeInterval = 0.35
    static let doubleTapDistance: CGFloat = 24
    static let dragInterval: CFTimeInterval = 0.05

    init() {
        pinch = UIPinchGestureRecognizer()
        super.init(frame: .zero)
        clipsToBounds = true
        imageView.contentMode = .scaleToFill
        imageView.layer.minificationFilter = .trilinear
        addSubview(imageView)
        isAccessibilityElement = true
        accessibilityTraits = [.image, .allowsDirectInteraction]

        let tapRecognizer = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        pinch.addTarget(self, action: #selector(pinched(_:)))
        pinch.delegate = self
        [tapRecognizer, pan, pinch].forEach(addGestureRecognizer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ picture: TaskBrowser.Picture?, of tabID: String?) {
        let size = picture.map { CGSize(width: $0.viewportWidth, height: $0.viewportHeight) } ?? viewport
        let sameTab = tabID == self.tabID
        if !sameTab {
            self.tabID = tabID
            tappedAt = nil
            lastTap = nil
            shift = 0
            scale = 1
            offset = .zero
        }
        if sameTab, picture?.image !== shown, shown != nil, picture != nil, size != viewport,
           !UIAccessibility.isReduceMotionEnabled {
            fadeOutgoingPicture()
        }
        if size != viewport {
            viewport = size
            scale = 1
            offset = .zero
        }
        if picture?.image !== shown {
            shown = picture?.image
            imageView.image = shown
        }
        let edge = picture?.edge?.withAlphaComponent(0.55)
        if edge != backgroundColor {
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled || backgroundColor == nil ? 0 : 0.12) {
                self.backgroundColor = edge
            }
        }
        setNeedsLayout()
    }

    private func fadeOutgoingPicture() {
        let outgoing = UIImageView(image: shown)
        outgoing.contentMode = .scaleToFill
        outgoing.frame = imageView.frame
        insertSubview(outgoing, aboveSubview: imageView)
        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut]) {
            outgoing.alpha = 0
        } completion: { _ in
            outgoing.removeFromSuperview()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != laidOut {
            laidOut = bounds.size
            scale = 1
            offset = .zero
        }
        place()
    }

    private var fit: CGFloat {
        guard viewport.width > 0, viewport.height > 0, bounds.width > 0, bounds.height > 0 else { return 0 }
        return min(bounds.width / viewport.width, bounds.height / viewport.height)
    }

    private var baseLeft: CGFloat { (bounds.width - viewport.width * fit) / 2 }

    private var drawn: CGRect {
        CGRect(x: baseLeft + offset.x, y: offset.y - shift, width: viewport.width * fit * scale,
               height: viewport.height * fit * scale)
    }

    private func place() {
        UIView.performWithoutAnimation { imageView.frame = shown == nil || fit <= 0 ? .zero : drawn }
    }

    private func page(_ point: CGPoint) -> CGPoint? {
        guard fit > 0, let held = pageHeld(point) else { return nil }
        let rect = drawn
        return rect.contains(point) ? held : nil
    }

    private func pageHeld(_ point: CGPoint) -> CGPoint? {
        guard fit > 0 else { return nil }
        let rect = drawn
        let x = (point.x - rect.minX) / (fit * scale)
        let y = (point.y - rect.minY) / (fit * scale)
        return CGPoint(x: min(max(x, 0), viewport.width), y: min(max(y, 0), viewport.height))
    }

    private func held(_ offset: CGPoint, scale: CGFloat) -> CGPoint {
        let width = viewport.width * fit * scale
        let height = viewport.height * fit * scale
        let x = width <= bounds.width ? (bounds.width - width) / 2 - baseLeft
            : min(max(offset.x, bounds.width - width - baseLeft), -baseLeft)
        let y = height <= bounds.height ? 0 : min(max(offset.y, bounds.height - height), 0)
        return CGPoint(x: x, y: y)
    }

    private func moveForKeyboard() {
        let target: CGFloat = if let tappedAt, covered > 0 {
            min(max(tappedAt - (bounds.height - covered) * Self.keyboardAnchor, 0), covered)
        } else {
            0
        }
        guard target != shift else { return }
        shift = target
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            self.imageView.frame = self.shown == nil || self.fit <= 0 ? .zero : self.drawn
        }
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        guard let target = page(point) else { return }
        let now = CACurrentMediaTime()
        let second = lastTap.map {
            now - $0.time < Self.doubleTapInterval && hypot(point.x - $0.point.x, point.y - $0.point.y) < Self.doubleTapDistance
        } ?? false
        tap(target.x, target.y, second ? 2 : 1)
        lastTap = second ? nil : (now, point)
        tappedAt = point.y + shift
    }

    @objc private func panned(_ recognizer: UIPanGestureRecognizer) {
        let point = recognizer.location(in: self)
        let pinching = pinch.state == .began || pinch.state == .changed
        switch recognizer.state {
        case .began:
            let moved = recognizer.translation(in: self)
            recognizer.setTranslation(.zero, in: self)
            if isDragging, !pinching, let start = page(CGPoint(x: point.x - moved.x, y: point.y - moved.y)) {
                mouse("down", start.x, start.y)
                dragsPage = true
                lastMove = 0
            } else if !isDragging {
                scrollPage(by: moved, at: point)
            }
        case .changed:
            if pinching {
                endDrag(at: point)
                return
            }
            if dragsPage {
                let now = CACurrentMediaTime()
                guard now - lastMove >= Self.dragInterval, let at = pageHeld(point) else { return }
                lastMove = now
                mouse("move", at.x, at.y)
            } else if !isDragging {
                let moved = recognizer.translation(in: self)
                recognizer.setTranslation(.zero, in: self)
                scrollPage(by: moved, at: point)
            }
        default:
            endDrag(at: point)
        }
    }

    private func scrollPage(by moved: CGPoint, at point: CGPoint) {
        guard fit > 0, let at = pageHeld(point) else { return }
        let perPoint = 1 / (fit * scale)
        scroll(at.x, at.y, -moved.x * perPoint, -moved.y * perPoint)
    }

    private func endDrag(at point: CGPoint) {
        guard dragsPage else { return }
        dragsPage = false
        if let at = pageHeld(point) { mouse("up", at.x, at.y) }
    }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        guard fit > 0 else { return }
        let centroid = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            lastPinch = centroid
        case .changed:
            let pan = recognizer.numberOfTouches >= 2 ? lastPinch.map { CGPoint(x: centroid.x - $0.x, y: centroid.y - $0.y) }
                ?? .zero : .zero
            lastPinch = recognizer.numberOfTouches >= 2 ? centroid : nil
            let newScale = min(max(scale * recognizer.scale, 1), Self.maxZoom)
            recognizer.scale = 1
            let base = CGPoint(x: baseLeft, y: -shift)
            let local = CGPoint(x: (centroid.x - base.x - offset.x) / scale, y: (centroid.y - base.y - offset.y) / scale)
            offset = held(CGPoint(x: centroid.x - base.x - local.x * newScale + pan.x,
                                  y: centroid.y - base.y - local.y * newScale + pan.y), scale: newScale)
            scale = newScale
            place()
        default:
            lastPinch = nil
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

@MainActor
final class TabTyping {
    fileprivate weak var field: TabTypingTextField?
    private var raiseTask: Task<Void, Never>?

    func commit() { field?.commitAll() }

    func clear() {
        raiseTask?.cancel()
        field?.clear()
    }

    func beginTyping() {
        raiseTask?.cancel()
        raiseTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let field = self?.field, !field.isFirstResponder else { return }
            field.becomeFirstResponder()
        }
    }

    func discard() {
        raiseTask?.cancel()
        guard let field else { return }
        field.clear()
        if field.isFirstResponder { field.resignFirstResponder() }
    }

    func endTyping() {
        raiseTask?.cancel()
        guard let field else { return }
        if field.isFirstResponder {
            field.commitAll()
            field.resignFirstResponder()
        } else {
            field.clear()
        }
    }
}

struct TabTypingField: UIViewRepresentable {
    let typing: TabTyping
    let isPassword: Bool
    let inputMode: String?
    let typed: (TypedText.Typed) -> Void
    let key: (String) -> Void
    let editing: (Bool) -> Void

    func makeUIView(context: Context) -> TabTypingTextField {
        let field = TabTypingTextField()
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: TabTypingTextField, context: Context) {
        typing.field = field
        field.typed = typed
        field.key = key
        field.editingChanged = editing
        field.isPassword = isPassword
        field.keyboard = Self.keyboardType(isPassword ? nil : inputMode)
        field.isEnabled = context.environment.isEnabled
    }

    static func keyboardType(_ inputMode: String?) -> UIKeyboardType {
        switch inputMode {
        case "email": .emailAddress
        case "url": .URL
        case "tel": .phonePad
        case "numeric": .numberPad
        case "decimal": .decimalPad
        case "search": .webSearch
        default: .default
        }
    }

    static func dismantleUIView(_ field: TabTypingTextField, coordinator: ()) {
        field.clear()
    }
}

final class TabTypingTextField: UITextField, UITextFieldDelegate {
    var typed: (TypedText.Typed) -> Void = { _ in }
    var key: (String) -> Void = { _ in }
    var editingChanged: (Bool) -> Void = { _ in }
    var isPassword = false {
        didSet {
            guard isPassword != oldValue else { return }
            clear()
            isSecureTextEntry = isPassword
            if isFirstResponder { reloadInputViews() }
        }
    }
    var keyboard: UIKeyboardType = .default {
        didSet {
            guard keyboard != oldValue else { return }
            keyboardType = keyboard
            if isFirstResponder { reloadInputViews() }
        }
    }

    private var sent = TypedText()

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        font = .preferredFont(forTextStyle: .body)
        adjustsFontForContentSizeCategory = true
        autocapitalizationType = .none
        autocorrectionType = .no
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        inlinePredictionType = .no
        enablesReturnKeyAutomatically = false
        addTarget(self, action: #selector(edited), for: .editingChanged)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func edited() { read() }

    private func read(committing: Bool = false) {
        let text = text ?? ""
        let composing = committing ? nil : markedTextRange.map { offset(from: beginningOfDocument, to: $0.start) }
        let inPlace = !committing && textInputMode?.primaryLanguage?.hasPrefix("ko") == true
        for item in sent.changed(text, composingFrom: composing, composesInPlace: inPlace) { typed(item) }
    }

    func commitAll() {
        if markedTextRange != nil { unmarkText() }
        read(committing: true)
        clear()
    }

    func clear() {
        sent.reset()
        if text?.isEmpty == false { text = "" }
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        if isSecureTextEntry { clear() }
        editingChanged(true)
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        editingChanged(false)
    }

    func textFieldDidChangeSelection(_ textField: UITextField) {
        if markedTextRange == nil, let selected = selectedTextRange,
           offset(from: selected.start, to: endOfDocument) != 0 || offset(from: selected.end, to: endOfDocument) != 0 {
            selectedTextRange = textRange(from: endOfDocument, to: endOfDocument)
        }
        read()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        commitAll()
        key("Enter")
        return false
    }

    override func deleteBackward() {
        if text?.isEmpty != false {
            key("Backspace")
        } else {
            super.deleteBackward()
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(tabForward))
        let back = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(tabBackward))
        tab.wantsPriorityOverSystemBehavior = true
        back.wantsPriorityOverSystemBehavior = true
        return [tab, back]
    }

    @objc private func tabForward() {
        commitAll()
        key("Tab")
    }

    @objc private func tabBackward() {
        commitAll()
        key("Shift+Tab")
    }
}
