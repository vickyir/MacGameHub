import AppKit
import GameController
import HubCore

/// Feeds ``ControllerBridge`` from macOS's GameController framework for as long as MacGameHub runs.
///
/// Games are frontmost while they run, so background events have to be enabled explicitly or
/// GameController would stop delivering input the moment a game takes focus.
@MainActor
final class ControllerBridgeService {
    private let bridge: ControllerBridge
    /// Which slot each controller has; keeps a pad that reconnects in its player (see ``ControllerSlots``).
    private var slots = ControllerSlots<ObjectIdentifier>()
    private var controllers: [ObjectIdentifier: GCController] = [:]
    private var heartbeat: Timer?
    private var observers: [NSObjectProtocol] = []

    init(fileURL: URL) {
        bridge = ControllerBridge(fileURL: fileURL)
    }

    func start() {
        GCController.shouldMonitorBackgroundEvents = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            MainActor.assumeIsolated { self?.attach(controller) }
        })
        observers.append(center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
            guard let controller = note.object as? GCController else { return }
            MainActor.assumeIsolated { self?.detach(controller) }
        })
        observers.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.bridge.disconnectAll() }
        })
        GCController.controllers().forEach(attach)
        bridge.disconnectAll() // fresh file, then the controllers above fill it on their first input
        GCController.controllers().forEach { publish($0) }
        heartbeat = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.bridge.beat() }
        }
    }

    private func attach(_ controller: GCController) {
        let id = ObjectIdentifier(controller)
        guard let pad = controller.extendedGamepad, controllers[id] == nil,
              let slot = slots.attach(id, kind: Self.kind(of: controller)) else { return }
        controllers[id] = controller
        controller.playerIndex = GCControllerPlayerIndex(rawValue: slot) ?? .indexUnset
        pad.valueChangedHandler = { [weak self, weak controller] _, _ in
            guard let controller else { return }
            MainActor.assumeIsolated { self?.publish(controller) }
        }
        publish(controller)
    }

    private func detach(_ controller: GCController) {
        let id = ObjectIdentifier(controller)
        controllers[id] = nil
        switch slots.detach(id) {
        case nil:
            return
        case .move(let other, let from, let to)?:
            controllers[other]?.playerIndex = GCControllerPlayerIndex(rawValue: to) ?? .indexUnset
            bridge.move(from: from, to: to)
        case .hold(let slot, let token)?:
            bridge.update(slot: slot, pad: BridgePad())
            Timer.scheduledTimer(withTimeInterval: ControllerSlots<ObjectIdentifier>.holdTime, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.slots.release(slot: slot, token: token) else { return }
                    self.bridge.update(slot: slot, pad: nil)
                }
            }
        }
    }

    /// What kind of controller this is; two connections of one pad match, as do two identical pads.
    private static func kind(of controller: GCController) -> String {
        "\(controller.vendorName ?? "?")|\(controller.productCategory)"
    }

    private func publish(_ controller: GCController) {
        guard let slot = slots.slot(of: ObjectIdentifier(controller)), let gamepad = controller.extendedGamepad else { return }
        bridge.update(slot: slot, pad: Self.pad(from: gamepad))
    }

    static func pad(from g: GCExtendedGamepad) -> BridgePad {
        var pad = BridgePad()
        let buttons: [(GCControllerButtonInput?, UInt16)] = [
            (g.buttonA, BridgePad.a), (g.buttonB, BridgePad.b), (g.buttonX, BridgePad.x), (g.buttonY, BridgePad.y),
            (g.leftShoulder, BridgePad.leftShoulder), (g.rightShoulder, BridgePad.rightShoulder),
            (g.buttonMenu, BridgePad.start), (g.buttonOptions, BridgePad.back), (g.buttonHome, BridgePad.guide),
            (g.leftThumbstickButton, BridgePad.leftThumb), (g.rightThumbstickButton, BridgePad.rightThumb),
            (g.dpad.up, BridgePad.dpadUp), (g.dpad.down, BridgePad.dpadDown),
            (g.dpad.left, BridgePad.dpadLeft), (g.dpad.right, BridgePad.dpadRight),
        ]
        for (button, bit) in buttons where button?.isPressed == true { pad.buttons |= bit }
        pad.leftTrigger = BridgePad.trigger(g.leftTrigger.value)
        pad.rightTrigger = BridgePad.trigger(g.rightTrigger.value)
        // GameController and XInput agree: up and right are positive.
        pad.leftX = BridgePad.axis(g.leftThumbstick.xAxis.value)
        pad.leftY = BridgePad.axis(g.leftThumbstick.yAxis.value)
        pad.rightX = BridgePad.axis(g.rightThumbstick.xAxis.value)
        pad.rightY = BridgePad.axis(g.rightThumbstick.yAxis.value)
        return pad
    }
}
