// SPDX-License-Identifier: MIT
import NeiroKit
import SwiftUI

// Keep desktop input in the focused keyboard only. A touch, a mouse and
// separate typing keys can release independently, even over the same pitch.
enum Contact: Hashable {
    case mouse, typing(UInt16), touch(ObjectIdentifier), accessible(Int)
}

struct PressedKeys {
    private var held: [Contact: UInt8] = [:]

    func contains(_ note: UInt8) -> Bool { held.values.contains(note) }

    mutating func set(_ contact: Contact, _ note: UInt8?, send: (UInt8, Bool) -> Void) {
        guard held[contact] != note else { return }
        if let old = held.removeValue(forKey: contact), !contains(old) { send(old, false) }
        if let note, note < 128 {
            if !contains(note) { send(note, true) }
            held[contact] = note
        }
    }

    mutating func release(send: (UInt8, Bool) -> Void) {
        for note in Set(held.values) { send(note, false) }
        held.removeAll()
    }
}

struct KeyLayout {
    struct Key: Identifiable {
        let id: Int
        let black: Bool
        let frame: CGRect
    }
    let keys: [Key]

    init(size: CGSize) {
        let white = [0, 2, 4, 5, 7, 9, 11]
        let count = size.width < 480 ? 8 : 15
        let width = size.width / CGFloat(count)
        var first: [Key] = [], second: [Key] = []
        for i in 0..<count {
            let step = white[i % 7]
            let note = (i / 7) * 12 + step
            let x = CGFloat(i) * width
            first.append(Key(id: note, black: false, frame: .init(x: x, y: 0, width: width, height: size.height)))
            if step == 4 || step == 11 || i + 1 == count { continue }
            let black = CGRect(x: x + 0.69 * width, y: 0, width: 0.62 * width, height: size.height * 0.61)
            second.append(Key(id: note + 1, black: true, frame: black))
        }
        keys = first + second
    }

    func note(at point: CGPoint) -> Int? { keys.last { $0.frame.contains(point) }?.id }
}

struct Keys: View {
    let live: LiveInstrument
    let base: Int
    @State private var pressed = PressedKeys()
    private let letters = Array("AWSEDFTGYHUJK")
    private let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]

    private func send(_ note: UInt8, _ down: Bool) {
        live.send(down ? 0x90 : 0x80, note, down ? 106 : 0, port: .b)
    }

    private func set(_ contact: Contact, _ step: Int?) {
        pressed.set(contact, step.flatMap { UInt8(exactly: base + $0) }, send: send)
    }

    private func release() { pressed.release(send: send) }

    var body: some View {
        GeometryReader { proxy in
            let layout = KeyLayout(size: proxy.size)
            ZStack(alignment: .topLeading) {
                ForEach(layout.keys) { key in
                    let active = pressed.contains(UInt8(base + key.id))
                    let light = [Color(white: 0.82), Color(white: 0.98), .white]
                    let dark = [Color(white: 0.07), Color(white: 0.19), Color(white: 0.08)]
                    let down = [Color.teal, Color.mint]
                    let label = names[key.id % 12] + String((base + key.id) / 12 - 1)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(LinearGradient(colors: active ? down : key.black ? dark : light,
                                             startPoint: .top, endPoint: .bottom))
                        .overlay(alignment: .bottom) {
                            VStack(spacing: 3) {
                                if key.id % 12 == 0 { Text(label).font(.caption2.bold()) }
                                #if os(macOS)
                                if key.id < letters.count {
                                    Text(String(letters[key.id])).font(.caption.monospaced())
                                }
                                #endif
                            }
                            .foregroundStyle(key.black ? Color(white: 0.85) : Color(white: 0.32))
                            .padding(.bottom, 9)
                        }
                        .frame(width: max(1, key.frame.width - 1), height: key.frame.height)
                        .shadow(color: .black.opacity(key.black ? 0.48 : 0), radius: 1, y: 3)
                        .position(x: key.frame.midX, y: key.frame.midY)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(label)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction {
                            Task { @MainActor in
                                set(.accessible(key.id), key.id)
                                try? await Task.sleep(for: .milliseconds(240))
                                set(.accessible(key.id), nil)
                            }
                        }
                }
                KeySurface(layout: layout, change: set, release: release)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityHidden(true)
            }
        }
        .background(Color(white: 0.12))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.black.opacity(0.25)))
        .observeValue(base) { _ in release() }
        .onDisappear(perform: release)
    }
}

#if os(macOS)
private struct KeySurface: NSViewRepresentable {
    let layout: KeyLayout
    let change: (Contact, Int?) -> Void
    let release: () -> Void

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.input = self }

    final class Surface: NSView {
        var input: KeySurface?
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
        override func resignFirstResponder() -> Bool {
            input?.release()
            return true
        }
        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            mouseDragged(with: event)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let input else { return }
            input.change(.mouse, input.layout.note(at: convert(event.locationInWindow, from: nil)))
        }
        override func mouseUp(with event: NSEvent) { input?.change(.mouse, nil) }

        // Physical keys A W S E D F T G Y H U J K on a JIS or US keyboard.
        private let codes: [UInt16] = [0, 13, 1, 14, 2, 3, 17, 5, 16, 4, 32, 38, 40]
        override func keyDown(with event: NSEvent) {
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  let note = codes.firstIndex(of: event.keyCode) else {
                super.keyDown(with: event)
                return
            }
            if !event.isARepeat { input?.change(.typing(event.keyCode), note) }
        }
        override func keyUp(with event: NSEvent) {
            if codes.contains(event.keyCode) { input?.change(.typing(event.keyCode), nil) }
            else { super.keyUp(with: event) }
        }
    }
}
#else
private struct KeySurface: UIViewRepresentable {
    let layout: KeyLayout
    let change: (Contact, Int?) -> Void
    let release: () -> Void

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.isMultipleTouchEnabled = true
        return view
    }
    func updateUIView(_ view: Surface, context: Context) { view.input = self }

    final class Surface: UIView {
        var input: KeySurface?
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            touchesMoved(touches, with: event)
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let input else { return }
            for touch in touches {
                let note = input.layout.note(at: touch.location(in: self))
                input.change(.touch(ObjectIdentifier(touch)), note)
            }
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            for touch in touches { input?.change(.touch(ObjectIdentifier(touch)), nil) }
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            touchesEnded(touches, with: event)
        }
    }
}
#endif
