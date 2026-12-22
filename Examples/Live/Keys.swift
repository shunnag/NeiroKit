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

    // UIKit reports a set of changed touches. A key that stays covered
    // must remain down even if a different finger covers it after the move.
    mutating func set(_ changes: [(Contact, UInt8?)], send: (UInt8, Bool) -> Void) {
        if changes.count == 1 {
            set(changes[0].0, changes[0].1, send: send)
            return
        }
        guard changes.contains(where: { held[$0.0] != $0.1 }) else { return }
        let before = Set(held.values)
        for (contact, note) in changes {
            if let note, note < 128 { held[contact] = note }
            else { held.removeValue(forKey: contact) }
        }
        let after = Set(held.values)
        for note in before.subtracting(after).sorted() { send(note, false) }
        for note in after.subtracting(before).sorted() { send(note, true) }
    }

    mutating func release(send: (UInt8, Bool) -> Void) {
        for note in Set(held.values).sorted() { send(note, false) }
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

struct EmptyKeyboard: View {
    let destination: Int?
    let move: (Int) -> Void

    var body: some View {
        VStack(spacing: 4) {
            if let destination {
                Text("この範囲にサンプルがありません")
                Button("C\(destination / 12 - 1) から弾く") { move(destination) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            } else {
                Text("画面鍵盤で使えるサンプルがありません")
            }
        }
        .font(.caption)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 6)
    }
}

struct Keys: View {
    let live: LiveInstrument
    let samples: ScreenSamples
    @Binding var base: Int
    @State private var pressed = PressedKeys()
    private let letters = Array("AWSEDFTGYHUJK")
    private let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]

    // One UI event can include a chord or both ends of a slide. Finish
    // building the messages before handing any of them to the renderer.
    private func apply(_ changes: (_ emit: (UInt8, Bool) -> Void) -> Void) {
        var bytes = [UInt8]()
        changes { note, down in
            bytes.append(down ? 0x90 : 0x80)
            bytes.append(note)
            bytes.append(down ? ScreenSamples.velocity : 0)
        }
        if !bytes.isEmpty { live.sendChannelMessages(bytes, port: .b) }
    }

    private func set(_ contact: Contact, _ step: Int?) {
        let note = step.flatMap { UInt8(exactly: base + $0) }
        apply { pressed.set(contact, note, send: $0) }
    }

    #if !os(macOS)
    private func set(_ updates: [(Contact, Int?)]) {
        let notes = updates.map { contact, step in (contact, step.flatMap { UInt8(exactly: base + $0) }) }
        apply { pressed.set(notes, send: $0) }
    }
    #endif

    private func release() { apply { pressed.release(send: $0) } }

    var body: some View {
        GeometryReader { proxy in
            let layout = KeyLayout(size: proxy.size)
            let empty = samples.count(base: base, width: layout.keys.count) == 0
            ZStack(alignment: .topLeading) {
                ForEach(layout.keys) { key in
                    let active = pressed.contains(UInt8(base + key.id))
                    let sampled = samples.contains(base + key.id)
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
                        .overlay(alignment: .top) {
                            if !sampled && !empty {
                                Image(systemName: "speaker.slash.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(key.black ? Color.white : Color.black)
                                    .padding(.top, 5)
                            }
                        }
                        .frame(width: max(1, key.frame.width - 1), height: key.frame.height)
                        .shadow(color: .black.opacity(key.black ? 0.48 : 0), radius: 1, y: 3)
                        .position(x: key.frame.midX, y: key.frame.midY)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(label)
                        .accessibilityValue(sampled ? "" : "画面鍵盤の強さに対応するサンプルなし")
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
            .overlay {
                if empty {
                    ZStack {
                        Color.black.opacity(0.45).allowsHitTesting(false)
                        EmptyKeyboard(destination: samples.suggestion(from: base, width: layout.keys.count)) {
                            base = $0
                        }
                    }
                }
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
    let change: ([(Contact, Int?)]) -> Void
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
            input.change(touches.map { touch in
                (.touch(ObjectIdentifier(touch)), input.layout.note(at: touch.location(in: self)))
            })
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            input?.change(touches.map { (.touch(ObjectIdentifier($0)), nil) })
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            touchesEnded(touches, with: event)
        }
    }
}
#endif
