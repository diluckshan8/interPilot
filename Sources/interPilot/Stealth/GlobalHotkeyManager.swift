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

        let mods = UInt32(cmdKey | shiftKey)
        let bindings: [(GlobalHotkeyAction, Int)] = [
            (.toggleStealth, kVK_ANSI_H),
            (.toggleListening, kVK_ANSI_L),
            (.forceAnswer, kVK_Return),
            (.forceAnswerKeypad, kVK_ANSI_KeypadEnter),
            (.opacityDown, kVK_ANSI_LeftBracket),
            (.opacityUp, kVK_ANSI_RightBracket),
            (.nudgeLeft, kVK_LeftArrow),
            (.nudgeRight, kVK_RightArrow),
            (.nudgeUp, kVK_UpArrow),
            (.nudgeDown, kVK_DownArrow),
            (.toggleClickThrough, kVK_ANSI_M),
            (.clearMemory, kVK_ANSI_K),
            (.expandTopAnswer, kVK_ANSI_D),
            (.capturePresetScreen, kVK_ANSI_S),
            (.selectScreenPresetRegion, kVK_ANSI_P)
        ]

        for (action, keyCode) in bindings {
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
