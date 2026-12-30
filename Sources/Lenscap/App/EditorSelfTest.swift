import AppKit

/// Window-level regression checks: `Lenscap --selftest-editor`.
@MainActor
enum EditorSelfTest {
    static func run() -> Bool {
        var ok = true
        func check(_ name: String, _ pass: Bool) {
            print("\(pass ? "PASS" : "FAIL")  \(name)")
            if !pass { ok = false }
        }
        func makeEditor(text: Bool = false) -> AnnoEditorController {
            var doc = AnnoDoc(base: UISnapshot.sampleScreenshot(), baseSize: CGSize(width: 600, height: 380))
            if text {
                var item = AnnoItem(kind: .text)
                item.text = "Escape regression fixture"
                item.p1 = CGPoint(x: 40, y: 40)
                doc.items = [item]
            }
            let editor = AnnoEditorController(doc: doc, sourceURL: nil, projectURL: nil)
            editor.showWindow(nil)
            editor.window?.makeKeyAndOrderFront(nil)
            editor.didPresent()
            return editor
        }
        func escape(_ window: NSWindow) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: window.windowNumber, context: nil,
                                        characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                        isARepeat: false, keyCode: 53)!
            window.sendEvent(event)
        }
        func respondToAlert(_ response: NSApplication.ModalResponse) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                NSApp.stopModal(withCode: response)
            }
        }

        let clean = makeEditor()
        escape(clean.window!)
        check("Escape closes clean editor", clean.window?.isVisible == false)

        let crop = makeEditor()
        crop.setTool(.crop)
        escape(crop.window!)
        check("Escape closes editor with crop tool active", crop.window?.isVisible == false)

        let text = makeEditor(text: true)
        text.canvas.beginTextEditing(text.doc.items[0].id)
        text.window?.isDocumentEdited = false
        check("text annotation owns first responder", text.window?.firstResponder is AnnoTextView)
        escape(text.window!)
        check("Escape closes editor while editing text", text.window?.isVisible == false)

        let dirty = makeEditor(text: true)
        dirty.window?.isDocumentEdited = true
        respondToAlert(.alertThirdButtonReturn)
        escape(dirty.window!)
        check("Cancel preserves unsaved editor", dirty.window?.isVisible == true && dirty.window?.isDocumentEdited == true)
        respondToAlert(.alertSecondButtonReturn)
        escape(dirty.window!)
        check("Don't Save confirms editor close", dirty.window?.isVisible == false)

        let saved = makeEditor(text: true)
        let saveURL = FileManager.default.temporaryDirectory.appendingPathComponent("lenscap-escape-\(UUID().uuidString).png")
        // A supported source URL keeps this probe isolated from the user's export folder.
        let saveEditor = AnnoEditorController(doc: saved.doc, sourceURL: saveURL, projectURL: nil)
        saved.window?.close()
        saveEditor.showWindow(nil)
        saveEditor.window?.isDocumentEdited = true
        respondToAlert(.alertFirstButtonReturn)
        escape(saveEditor.window!)
        check("Save writes image before closing", FileManager.default.fileExists(atPath: saveURL.path) && saveEditor.window?.isVisible == false)
        try? FileManager.default.removeItem(at: saveURL)
        return ok
    }
}
