import AppKit
import CCef
import CefBase
import Foundation

// CEF's portable input events (`send_mouse_event`, `send_wheel_event`,
// `send_keyboard_event`, `send_gesture_event`, API version 15800). Unlike
// the offscreen input methods, they reach windowed and Chrome-style pages
// as well as offscreen ones, and go straight to web content: no AppKit
// event, no window focus or mouse capture, no input method.

/// A mouse event sent to web content with ``CefPage/send(_:)-(CefMouseInputEvent)``.
public struct CefMouseInputEvent: Sendable, Equatable {
    /// What the mouse did.
    public enum Kind: Sendable, Equatable {
        case down, up, move, enter, leave
        /// A request for the context menu, as a right click or Control-click makes.
        case contextMenu
    }

    public var kind: Kind
    /// The position in points from the top-left of the page's view.
    public var location: CGPoint
    /// The position on screen, in points from the top-left of the main
    /// display. When nil, it is worked out from the page's view.
    public var screenLocation: CGPoint?
    /// The button pressed or released, for ``Kind/down`` and ``Kind/up``;
    /// the one held while moving; nil for none.
    public var button: CefMouseButton?
    /// 1 for a single click, 2 for a double click, and so on; 0 for events
    /// that are not clicks.
    public var clickCount: Int
    /// The modifier keys held. The held mouse buttons are added from
    /// ``button`` when the modifiers name none.
    public var modifiers: CefEventModifiers
    public var pointerType: CefTouchEvent.PointerType
    /// The pressure, from 0 to 1, or nil when the device reports none.
    public var pressure: Double?

    public init(
        _ kind: Kind, at location: CGPoint, screenLocation: CGPoint? = nil, button: CefMouseButton? = nil,
        clickCount: Int = 0, modifiers: CefEventModifiers = [], pointerType: CefTouchEvent.PointerType = .mouse,
        pressure: Double? = nil
    ) {
        self.kind = kind
        self.location = location
        self.screenLocation = screenLocation
        self.button = button
        self.clickCount = clickCount
        self.modifiers = modifiers
        self.pointerType = pointerType
        self.pressure = pressure
    }

    func cefValue(screen: CGPoint) -> cef_mouse_input_event_t {
        var event = cef_mouse_input_event_t()
        event.size = MemoryLayout<cef_mouse_input_event_t>.stride
        event.type = switch kind {
        case .down: CEF_MOUSE_EVENT_DOWN
        case .up: CEF_MOUSE_EVENT_UP
        case .move: CEF_MOUSE_EVENT_MOVE
        case .enter: CEF_MOUSE_EVENT_ENTER
        case .leave: CEF_MOUSE_EVENT_LEAVE
        case .contextMenu: CEF_MOUSE_EVENT_CONTEXT_MENU
        }
        var modifiers = modifiers
        let buttons: CefEventModifiers = [.leftMouseButton, .middleMouseButton, .rightMouseButton]
        if modifiers.isDisjoint(with: buttons), let button, kind != .up {
            modifiers.insert(button.heldModifier)
        }
        event.modifiers = modifiers.rawValue
        event.x = Float(location.x)
        event.y = Float(location.y)
        event.screen_x = Float(screen.x)
        event.screen_y = Float(screen.y)
        event.button = button?.inputValue ?? CEF_MOUSE_BUTTON_NONE
        event.click_count = Int32(clamping: max(clickCount, 0))
        event.pointer_type = pointerType.cefValue
        // Blink's identifier for the ordinary mouse pointer.
        event.pointer_id = Int32.max
        event.pressure = pressure.map { Float(min(max($0, 0), 1)) } ?? .nan
        event.device_id = -1
        // Chromium's MenuSourceType: 1 is the mouse.
        event.menu_source_type = kind == .contextMenu ? 1 : 0
        return event
    }
}

/// A scroll sent to web content with ``CefPage/send(_:)-(CefWheelInputEvent)``,
/// as a mouse wheel or trackpad makes.
public struct CefWheelInputEvent: Sendable, Equatable {
    /// What a delta counts.
    public enum Unit: Sendable, Equatable {
        /// Points, from a trackpad or a high-resolution wheel.
        case precisePoints
        /// Points, from a wheel that moves in steps.
        case points
        /// Pages.
        case pages
    }

    /// Where a trackpad scroll is in its sequence. A trackpad sends
    /// ``began``, ``changed`` events and ``ended``, then the same for its
    /// momentum; a mouse wheel sends none.
    public struct Phase: OptionSet, Sendable, Hashable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static let began = Self(rawValue: UInt32(CEF_WHEEL_PHASE_BEGAN.rawValue))
        public static let stationary = Self(rawValue: UInt32(CEF_WHEEL_PHASE_STATIONARY.rawValue))
        public static let changed = Self(rawValue: UInt32(CEF_WHEEL_PHASE_CHANGED.rawValue))
        public static let ended = Self(rawValue: UInt32(CEF_WHEEL_PHASE_ENDED.rawValue))
        public static let cancelled = Self(rawValue: UInt32(CEF_WHEEL_PHASE_CANCELLED.rawValue))
        public static let mayBegin = Self(rawValue: UInt32(CEF_WHEEL_PHASE_MAY_BEGIN.rawValue))
        /// No momentum follows. Valid only as a ``CefWheelInputEvent/momentumPhase``.
        public static let blocked = Self(rawValue: UInt32(CEF_WHEEL_PHASE_BLOCKED.rawValue))
    }

    /// The position in points from the top-left of the page's view.
    public var location: CGPoint
    /// The position on screen; when nil, worked out from the page's view.
    public var screenLocation: CGPoint?
    /// How far to scroll, in ``unit``s, positive toward the top and left
    /// of the page, as `NSEvent.scrollingDeltaX/Y` report: scrolling down
    /// is a negative `dy`.
    public var delta: CGVector
    public var unit: Unit
    public var phase: Phase
    public var momentumPhase: Phase
    public var modifiers: CefEventModifiers

    public init(
        at location: CGPoint, delta: CGVector, unit: Unit = .precisePoints, screenLocation: CGPoint? = nil,
        phase: Phase = [], momentumPhase: Phase = [], modifiers: CefEventModifiers = []
    ) {
        self.location = location
        self.screenLocation = screenLocation
        self.delta = delta
        self.unit = unit
        self.phase = phase
        self.momentumPhase = momentumPhase
        self.modifiers = modifiers
    }

    func cefValue(screen: CGPoint) -> cef_wheel_input_event_t {
        var event = cef_wheel_input_event_t()
        event.size = MemoryLayout<cef_wheel_input_event_t>.stride
        event.modifiers = modifiers.rawValue
        event.x = Float(location.x)
        event.y = Float(location.y)
        event.screen_x = Float(screen.x)
        event.screen_y = Float(screen.y)
        event.delta_x = Float(delta.dx)
        event.delta_y = Float(delta.dy)
        event.delta_units = switch unit {
        case .precisePoints: CEF_GESTURE_SCROLL_PRECISE_PIXEL
        case .points: CEF_GESTURE_SCROLL_PIXEL
        case .pages: CEF_GESTURE_SCROLL_PAGE
        }
        event.phase = cef_wheel_event_phase_t(rawValue: phase.subtracting(.blocked).rawValue)
        event.momentum_phase = cef_wheel_event_phase_t(rawValue: momentumPhase.rawValue)
        return event
    }
}

/// A key event sent to web content with ``CefPage/send(_:)-(CefKeyboardInputEvent)``.
///
/// The event carries the key's identity and text as they are, so the
/// result does not depend on the Mac's keyboard layout. Typing a
/// character takes three events: ``CefKeyEvent/Phase/rawKeyDown``,
/// ``CefKeyEvent/Phase/character`` (which inserts the text) and
/// ``CefKeyEvent/Phase/keyUp``; ``CefPage/press(_:modifiers:)`` and
/// ``CefPage/typeText(_:)`` send them.
public struct CefKeyboardInputEvent: Sendable, Equatable {
    /// A key: where it is on the keyboard (Chromium's DOM code, the DOM's
    /// `KeyboardEvent.code`) and what it means (the DOM key, `KeyboardEvent.key`).
    public struct Key: Sendable, Hashable {
        /// The physical key, in Chromium's USB-based `DomCode` encoding;
        /// 0 when unknown.
        public var domCode: UInt32
        /// The logical key, in Chromium's encoded `DomKey`.
        public var domKey: UInt32
        /// The text the key types, if any.
        public var text: String?

        public init(domCode: UInt32, domKey: UInt32, text: String? = nil) {
            self.domCode = domCode
            self.domKey = domKey
            self.text = text
        }

        /// The key that types `character`. Its DOM code is the key's on a
        /// US keyboard, or 0 for characters a US keyboard has no key for.
        public init(_ character: Character) {
            let scalar = character.unicodeScalars.first?.value ?? 0
            self.init(
                domCode: Self.usCode(for: character), domKey: UInt32(CEF_DOM_KEY_UNICODE_FLAG.rawValue) | scalar,
                text: String(character))
        }

        private static func named(_ code: cef_dom_code_t, _ key: cef_dom_key_t, text: String? = nil) -> Key {
            Key(domCode: UInt32(code.rawValue), domKey: UInt32(key.rawValue), text: text)
        }

        public static let enter = named(CEF_DOM_CODE_ENTER, CEF_DOM_KEY_ENTER, text: "\r")
        public static let tab = named(CEF_DOM_CODE_TAB, CEF_DOM_KEY_TAB, text: "\t")
        public static let space = named(CEF_DOM_CODE_SPACE, cef_dom_key_t(rawValue: CEF_DOM_KEY_UNICODE_FLAG.rawValue | 0x20), text: " ")
        public static let escape = named(CEF_DOM_CODE_ESCAPE, CEF_DOM_KEY_ESCAPE)
        public static let backspace = named(CEF_DOM_CODE_BACKSPACE, CEF_DOM_KEY_BACKSPACE)
        /// The forward-delete key.
        public static let delete = named(CEF_DOM_CODE_DEL, CEF_DOM_KEY_DEL)
        public static let arrowLeft = named(CEF_DOM_CODE_ARROW_LEFT, CEF_DOM_KEY_ARROW_LEFT)
        public static let arrowRight = named(CEF_DOM_CODE_ARROW_RIGHT, CEF_DOM_KEY_ARROW_RIGHT)
        public static let arrowUp = named(CEF_DOM_CODE_ARROW_UP, CEF_DOM_KEY_ARROW_UP)
        public static let arrowDown = named(CEF_DOM_CODE_ARROW_DOWN, CEF_DOM_KEY_ARROW_DOWN)
        public static let home = named(CEF_DOM_CODE_HOME, CEF_DOM_KEY_HOME)
        public static let end = named(CEF_DOM_CODE_END, CEF_DOM_KEY_END)
        public static let pageUp = named(CEF_DOM_CODE_PAGE_UP, CEF_DOM_KEY_PAGE_UP)
        public static let pageDown = named(CEF_DOM_CODE_PAGE_DOWN, CEF_DOM_KEY_PAGE_DOWN)
        public static let shift = named(CEF_DOM_CODE_SHIFT_LEFT, CEF_DOM_KEY_SHIFT)
        public static let control = named(CEF_DOM_CODE_CONTROL_LEFT, CEF_DOM_KEY_CONTROL)
        public static let option = named(CEF_DOM_CODE_ALT_LEFT, CEF_DOM_KEY_ALT)
        public static let command = named(CEF_DOM_CODE_META_LEFT, CEF_DOM_KEY_META)

        /// The function key F`number`, from 1 to 12.
        public static func function(_ number: Int) -> Key {
            let index = UInt32(min(max(number, 1), 12) - 1)
            return Key(domCode: UInt32(CEF_DOM_CODE_F1.rawValue) + index, domKey: UInt32(CEF_DOM_KEY_F1.rawValue) + index)
        }

        /// The USB usage of `character`'s key on a US keyboard.
        static func usCode(for character: Character) -> UInt32 {
            guard let ascii = character.lowercased().unicodeScalars.first?.value, character.unicodeScalars.count == 1 else {
                return 0
            }
            let letterA = UInt32(CEF_DOM_CODE_US_A.rawValue)
            switch ascii {
            case 0x61...0x7A: return letterA + ascii - 0x61
            case 0x31...0x39: return UInt32(CEF_DOM_CODE_DIGIT1.rawValue) + ascii - 0x31
            case 0x30: return UInt32(CEF_DOM_CODE_DIGIT0.rawValue)
            default: break
            }
            let shifted: [Character: Character] = [
                "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
                "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/",
                "~": "`",
            ]
            let base = shifted[character] ?? character
            if base != character, let digit = base.wholeNumberValue {
                return digit == 0 ? UInt32(CEF_DOM_CODE_DIGIT0.rawValue) : UInt32(CEF_DOM_CODE_DIGIT1.rawValue) + UInt32(digit - 1)
            }
            let punctuation: [Character: cef_dom_code_t] = [
                " ": CEF_DOM_CODE_SPACE, "-": CEF_DOM_CODE_MINUS, "=": CEF_DOM_CODE_EQUAL,
                "[": CEF_DOM_CODE_BRACKET_LEFT, "]": CEF_DOM_CODE_BRACKET_RIGHT, "\\": CEF_DOM_CODE_BACKSLASH,
                ";": CEF_DOM_CODE_SEMICOLON, "'": CEF_DOM_CODE_QUOTE, "`": CEF_DOM_CODE_BACKQUOTE,
                ",": CEF_DOM_CODE_COMMA, ".": CEF_DOM_CODE_PERIOD, "/": CEF_DOM_CODE_SLASH,
                "\r": CEF_DOM_CODE_ENTER, "\n": CEF_DOM_CODE_ENTER, "\t": CEF_DOM_CODE_TAB,
            ]
            return punctuation[base].map { UInt32($0.rawValue) } ?? 0
        }
    }

    public var phase: CefKeyEvent.Phase
    public var key: Key
    /// The text the event carries, at most three UTF-16 code units: what
    /// a ``CefKeyEvent/Phase/character`` event inserts. Defaults to the
    /// key's.
    public var text: String
    /// The text without modifiers other than Shift. Defaults to ``text``.
    public var unmodifiedText: String
    public var modifiers: CefEventModifiers
    /// The Windows virtual key code, which the DOM reports as `keyCode`.
    /// When nil, Chromium's mapping from the key's DOM code and key gives it.
    public var windowsKeyCode: Int?

    public init(
        _ phase: CefKeyEvent.Phase, key: Key, text: String? = nil, unmodifiedText: String? = nil,
        modifiers: CefEventModifiers = [], windowsKeyCode: Int? = nil
    ) {
        self.phase = phase
        self.key = key
        self.text = text ?? key.text ?? ""
        self.unmodifiedText = unmodifiedText ?? text ?? key.text ?? ""
        self.modifiers = modifiers
        self.windowsKeyCode = windowsKeyCode
    }

    /// The event Chromium makes of a key-down, key-up or modifier-change
    /// `NSEvent`, with the current keyboard layout: the way to forward
    /// real key presses. Nil for other events and for events whose
    /// characters do not fit (more than three UTF-16 code units).
    @MainActor
    public init?(_ event: NSEvent) {
        var raw = cef_keyboard_input_event_t()
        raw.size = MemoryLayout<cef_keyboard_input_event_t>.stride
        guard cef_keyboard_input_event_from_mac_event(Unmanaged.passUnretained(event).toOpaque(), &raw) != 0 else {
            return nil
        }
        self.init(raw: raw)
    }

    init(raw: cef_keyboard_input_event_t) {
        func string(_ units: (UInt16, UInt16, UInt16, UInt16)) -> String {
            let array = [units.0, units.1, units.2, units.3]
            return String(decoding: array.prefix { $0 != 0 }, as: UTF16.self)
        }
        let text = string(raw.text)
        self.init(
            CefKeyEvent.Phase(cefValue: raw.type), key: Key(domCode: raw.dom_code, domKey: raw.dom_key, text: text.isEmpty ? nil : text),
            text: text, unmodifiedText: string(raw.unmodified_text),
            modifiers: CefEventModifiers(rawValue: raw.modifiers), windowsKeyCode: Int(raw.windows_key_code))
    }

    var cefValue: cef_keyboard_input_event_t {
        func units(_ string: String) -> (UInt16, UInt16, UInt16, UInt16) {
            var array = Array(string.utf16.prefix(3))
            array += Array(repeating: 0, count: 4 - array.count)
            return (array[0], array[1], array[2], array[3])
        }
        var event = cef_keyboard_input_event_t()
        event.size = MemoryLayout<cef_keyboard_input_event_t>.stride
        event.type = phase.cefValue
        event.modifiers = modifiers.rawValue
        event.dom_code = key.domCode
        event.dom_key = key.domKey
        event.windows_key_code = Int32(
            truncatingIfNeeded: windowsKeyCode ?? Int(cef_windows_key_code_from_dom_code_and_key(key.domCode, key.domKey)))
        event.text = units(text)
        event.unmodified_text = units(unmodifiedText)
        return event
    }
}

/// A recognized gesture sent to web content with
/// ``CefPage/send(_:)-(CefGestureInputEvent)``: scrolling and pinching
/// as a trackpad reports them, or taps as a touch screen does.
///
/// Send whole sequences: a begin, updates, an end. To deliver raw touches
/// and let Chromium recognize the gestures, use
/// ``CefPage/sendTouchEvent(_:)``.
public struct CefGestureInputEvent: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case scrollBegin, scrollUpdate, scrollEnd
        case pinchBegin, pinchUpdate, pinchEnd
        case tapDown, tap, doubleTap, longPress
    }

    /// What made the gesture.
    public enum Device: Sendable, Equatable {
        case touchpad, touchscreen
    }

    public var kind: Kind
    /// The position in points from the top-left of the page's view: the
    /// pinch's centre, or the tap's position.
    public var location: CGPoint
    /// The position on screen; when nil, worked out from the page's view.
    public var screenLocation: CGPoint?
    public var device: Device
    /// For scrolls, how far, in points, positive toward the top and left.
    public var delta: CGVector
    /// For ``Kind/pinchUpdate``, the scale relative to the update before:
    /// above 1 zooms in.
    public var scale: Double
    /// For taps, how many.
    public var tapCount: Int
    public var modifiers: CefEventModifiers

    public init(
        _ kind: Kind, at location: CGPoint, screenLocation: CGPoint? = nil, device: Device = .touchpad,
        delta: CGVector = .zero, scale: Double = 1, tapCount: Int = 1, modifiers: CefEventModifiers = []
    ) {
        self.kind = kind
        self.location = location
        self.screenLocation = screenLocation
        self.device = device
        self.delta = delta
        self.scale = scale
        self.tapCount = tapCount
        self.modifiers = modifiers
    }

    func cefValue(screen: CGPoint) -> cef_gesture_input_event_t {
        var event = cef_gesture_input_event_t()
        event.size = MemoryLayout<cef_gesture_input_event_t>.stride
        event.type = switch kind {
        case .scrollBegin: CEF_GESTURE_EVENT_SCROLL_BEGIN
        case .scrollUpdate: CEF_GESTURE_EVENT_SCROLL_UPDATE
        case .scrollEnd: CEF_GESTURE_EVENT_SCROLL_END
        case .pinchBegin: CEF_GESTURE_EVENT_PINCH_BEGIN
        case .pinchUpdate: CEF_GESTURE_EVENT_PINCH_UPDATE
        case .pinchEnd: CEF_GESTURE_EVENT_PINCH_END
        case .tapDown: CEF_GESTURE_EVENT_TAP_DOWN
        case .tap: CEF_GESTURE_EVENT_TAP
        case .doubleTap: CEF_GESTURE_EVENT_DOUBLE_TAP
        case .longPress: CEF_GESTURE_EVENT_LONG_PRESS
        }
        event.modifiers = modifiers.rawValue
        event.x = Float(location.x)
        event.y = Float(location.y)
        event.screen_x = Float(screen.x)
        event.screen_y = Float(screen.y)
        event.source_device = device == .touchpad ? CEF_GESTURE_DEVICE_TOUCHPAD : CEF_GESTURE_DEVICE_TOUCHSCREEN
        event.primary_pointer_type = device == .touchpad ? CEF_POINTER_TYPE_MOUSE : CEF_POINTER_TYPE_TOUCH
        switch kind {
        case .scrollBegin, .scrollUpdate, .scrollEnd:
            event.delta_x = Float(delta.dx)
            event.delta_y = Float(delta.dy)
            if kind == .scrollUpdate {
                event.delta_x_unconstrained = event.delta_x
                event.delta_y_unconstrained = event.delta_y
            }
            event.delta_units = CEF_GESTURE_SCROLL_PRECISE_PIXEL
            if kind == .scrollBegin { event.pointer_count = device == .touchpad ? 2 : 1 }
        case .pinchUpdate:
            event.scale = Float(max(scale, .leastNormalMagnitude))
        case .tapDown, .tap, .doubleTap:
            event.tap_count = Int32(clamping: max(tapCount, 0))
            event.width = 1
            event.height = 1
        case .longPress:
            event.width = 1
            event.height = 1
        case .pinchBegin, .pinchEnd:
            break
        }
        return event
    }
}

extension CefMouseButton {
    var inputValue: cef_mouse_button_type_t {
        switch self {
        case .left: CEF_MOUSE_BUTTON_LEFT
        case .middle: CEF_MOUSE_BUTTON_MIDDLE
        case .right: CEF_MOUSE_BUTTON_RIGHT
        }
    }

    var heldModifier: CefEventModifiers {
        switch self {
        case .left: .leftMouseButton
        case .middle: .middleMouseButton
        case .right: .rightMouseButton
        }
    }
}

// MARK: - Sending

// Positions are in points from the top-left of the page's view, for every
// kind of page.
extension CefPage {
    /// Sends a mouse event to web content: windowed, Chrome-style and
    /// offscreen pages alike, from any frame's process. The event goes
    /// to the page's content only: it moves no AppKit cursor, focuses no
    /// window and reaches no control around the page.
    public func send(_ event: CefMouseInputEvent) {
        var raw = event.cefValue(screen: event.screenLocation ?? screenLocation(of: event.location))
        withHost { $0.pointee.send_mouse_event($0, &raw) }
    }

    /// Sends a scroll to web content: windowed, Chrome-style and offscreen
    /// pages alike.
    public func send(_ event: CefWheelInputEvent) {
        var raw = event.cefValue(screen: event.screenLocation ?? screenLocation(of: event.location))
        withHost { $0.pointee.send_wheel_event($0, &raw) }
    }

    /// Sends a key event to the focused element of the page's focused
    /// frame: windowed, Chrome-style and offscreen pages alike. The page
    /// needs focus (``hostViewDidBecomeKey()``); no input method runs,
    /// and the page's key handlers and Chromium's shortcuts apply as for
    /// a real key.
    public func send(_ event: CefKeyboardInputEvent) {
        var raw = event.cefValue
        withHost { $0.pointee.send_keyboard_event($0, &raw) }
    }

    /// Sends a recognized gesture to web content: windowed, Chrome-style
    /// and offscreen pages alike.
    public func send(_ event: CefGestureInputEvent) {
        var raw = event.cefValue(screen: event.screenLocation ?? screenLocation(of: event.location))
        withHost { $0.pointee.send_gesture_event($0, &raw) }
    }

    /// Clicks at `point`: a move there, a press and a release.
    public func click(
        at point: CGPoint, button: CefMouseButton = .left, clickCount: Int = 1, modifiers: CefEventModifiers = []
    ) {
        send(CefMouseInputEvent(.move, at: point, modifiers: modifiers))
        send(CefMouseInputEvent(.down, at: point, button: button, clickCount: clickCount, modifiers: modifiers))
        send(CefMouseInputEvent(.up, at: point, button: button, clickCount: clickCount, modifiers: modifiers))
    }

    /// Presses and releases `key`. A key with text types it, unless
    /// Command or Control is held, which makes the press a shortcut.
    public func press(_ key: CefKeyboardInputEvent.Key, modifiers: CefEventModifiers = []) {
        send(CefKeyboardInputEvent(.rawKeyDown, key: key, modifiers: modifiers))
        if key.text != nil, modifiers.isDisjoint(with: [.command, .control]) {
            send(CefKeyboardInputEvent(.character, key: key, modifiers: modifiers))
        }
        send(CefKeyboardInputEvent(.keyUp, key: key, modifiers: modifiers))
    }

    /// Types `text` into the focused element, a key press per character,
    /// as ``press(_:modifiers:)`` sends them. Characters a US keyboard
    /// types with Shift are sent with Shift held.
    public func typeText(_ text: String) {
        for character in text {
            guard character.utf16.count <= 3 else {
                // Longer than CEF's event can carry: inserted whole.
                insertTextIgnoringFocus(String(character))
                continue
            }
            let isShifted = character.isUppercase || "!@#$%^&*()_+{}|:\"<>?~".contains(character)
            press(CefKeyboardInputEvent.Key(character), modifiers: isShifted ? [.shift] : [])
        }
    }

    /// Scrolls by `delta` points at `point`, as one mouse-wheel step:
    /// positive toward the top and left, so scrolling down is a negative `dy`.
    public func scroll(at point: CGPoint, by delta: CGVector, modifiers: CefEventModifiers = []) {
        send(CefWheelInputEvent(at: point, delta: delta, unit: .points, modifiers: modifiers))
    }

    /// Inserts text an input event cannot carry, through the input method
    /// path for offscreen pages and the editing command for windowed ones.
    private func insertTextIgnoringFocus(_ text: String) {
        if isOffscreen {
            insertText(text)
        } else {
            let literal = (try? String(decoding: JSONEncoder().encode(text), as: UTF8.self)) ?? "\"\""
            executeJavaScript("document.execCommand('insertText', false, \(literal))")
        }
    }

    /// Where `point` of the page's view is on screen, in points from the
    /// top-left of the main display; `point` itself when no window shows
    /// the page.
    func screenLocation(of point: CGPoint) -> CGPoint {
        guard let view = isOffscreen ? hostView : (nativeView ?? hostView), let window = view.window else { return point }
        let local = view.isFlipped ? point : CGPoint(x: point.x, y: view.bounds.height - point.y)
        let onScreen = window.convertPoint(toScreen: view.convert(local, to: nil))
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return CGPoint(x: onScreen.x, y: top - onScreen.y)
    }
}
