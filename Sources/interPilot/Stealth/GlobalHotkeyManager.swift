import Carbon
import Foundation

public enum GlobalHotkeyAction: UInt32, Sendable {
    case toggleStealth = 1       // ⌘⇧H
    case toggleListening = 2     // ⌘⇧L
    case forceAnswer = 3         // ⌘⇧Enter
    case forceAnswerKeypad = 4   // ⌘⇧KeypadEnter
    case opacityDown = 5         // ⌘⇧[
    case opacityUp = 6           // ⌘⇧]
    case nudgeLeft = 7           // ⌘⇧←
    case nudgeRight = 8          // ⌘⇧→
    case nudgeUp = 9             // ⌘⇧↑
    case nudgeDown = 10          // ⌘⇧↓
    case toggleClickThrough = 11       // ⌘⇧M
    case clearMemory = 12              // ⌘⇧K
    case expandTopAnswer = 13          // ⌘⇧D
    case capturePresetScreen = 14      // ⌘⇧S
    case selectScreenPresetRegion = 15 // ⌘⇧P
    case scrollUp = 16                 // ⌘⌥↑
    case scrollDown = 17               // ⌘⌥↓
    case scrollPageUp = 18             // ⌘⌥PageUp (Fn+⌘⌥↑)
    case scrollPageDown = 19           // ⌘⌥PageDown (Fn+⌘⌥↓)
    case scrollPageUpShift = 20        // ⌘⇧PageUp (Fn+⌘⇧↑)
    case scrollPageDownShift = 21      // ⌘⇧PageDown (Fn+⌘⇧↓)
}

@MainActor
public final class GlobalHotkeyManager {
    public static let shared = GlobalHotkeyManager()

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var callback: ((GlobalHotkeyAction) -> Void)?

    private static let signature: OSType = 0x4950_4C54 // "IPLT"

    private init() {}

    public func registerAll(onAction: @escaping (GlobalHotkeyAction) -> Void) {
        unregisterAll()
        callback = onAction

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, hotKeyID.signature == GlobalHotkeyManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                guard let action = GlobalHotkeyAction(rawValue: hotKeyID.id) else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    manager.callback?(action)
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &eventHandlerRef
        )
        guard status == noErr else { return }

        let cmdShift = UInt32(cmdKey | shiftKey)
        let cmdOpt = UInt32(cmdKey | optionKey)
        let bindings: [(GlobalHotkeyAction, Int, UInt32)] = [
            (.toggleStealth, kVK_ANSI_H, cmdShift),
            (.toggleListening, kVK_ANSI_L, cmdShift),
            (.forceAnswer, kVK_Return, cmdShift),
            (.forceAnswerKeypad, kVK_ANSI_KeypadEnter, cmdShift),
            (.opacityDown, kVK_ANSI_LeftBracket, cmdShift),
            (.opacityUp, kVK_ANSI_RightBracket, cmdShift),
            (.nudgeLeft, kVK_LeftArrow, cmdShift),
            (.nudgeRight, kVK_RightArrow, cmdShift),
            (.nudgeUp, kVK_UpArrow, cmdShift),
            (.nudgeDown, kVK_DownArrow, cmdShift),
            (.toggleClickThrough, kVK_ANSI_M, cmdShift),
            (.clearMemory, kVK_ANSI_K, cmdShift),
            (.expandTopAnswer, kVK_ANSI_D, cmdShift),
            (.capturePresetScreen, kVK_ANSI_S, cmdShift),
            (.selectScreenPresetRegion, kVK_ANSI_P, cmdShift),
            (.scrollUp, kVK_UpArrow, cmdOpt),
            (.scrollDown, kVK_DownArrow, cmdOpt),
            (.scrollPageUp, kVK_PageUp, cmdOpt),
            (.scrollPageDown, kVK_PageDown, cmdOpt),
            (.scrollPageUpShift, kVK_PageUp, cmdShift),
            (.scrollPageDownShift, kVK_PageDown, cmdShift)
        ]

        for (action, keyCode, mods) in bindings {
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: action.rawValue)
            let regStatus = RegisterEventHotKey(
                UInt32(keyCode),
                mods,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if regStatus == noErr, let ref {
                hotKeyRefs.append(ref)
            }
        }
    }

    public func unregisterAll() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }
}
