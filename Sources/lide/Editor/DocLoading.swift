import AppKit

/// Opening big files: the first chunk is decoded by open(), the rest streams in slices.
extension Doc {
    static var maxFile = 512 << 20 // var so tests can lower it
    static let largeBytes = 8 << 20, firstChunk = 256 << 10, slice = 512 << 10

    /// Length of the part of `d` that can be shown now: up to the last newline (always a UTF-8 boundary).
    /// With no newline, everything except an unfinished UTF-8 sequence at the end.
    static func cutEnd(_ d: Data) -> Int {
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            var i = b.count
            while i > 0 { if b[i - 1] == 10 { return i }; i -= 1 }
            var j = b.count - 1, back = 0
            while j >= 0 && b[j] & 0xC0 == 0x80 && back < 3 { j -= 1; back += 1 }
            if j >= 0 {
                let need = b[j] >= 0xF0 ? 4 : b[j] >= 0xE0 ? 3 : b[j] >= 0xC0 ? 2 : 1
                if b.count - j < need { return j }
            }
            return b.count
        }
    }

    /// Decode into a real NSString (no Swift bridge). Invalid UTF-8 becomes U+FFFD and valid is false.
    static func decode(_ data: Data) -> (text: NSString, valid: Bool) {
        data.withUnsafeBytes { b in
            guard b.count > 0 else { return ("", true) }
            if let s = NSString(bytes: b.baseAddress!, length: b.count, encoding: String.Encoding.utf8.rawValue) { return (s, true) }
            return (NSString(string: String(decoding: b, as: UTF8.self)), false)
        }
    }

    /// Line starts (absolute, UTF-16) and widest column of one slice. `col` carries a line across slices.
    static func scan(_ s: NSString, base: Int, tab: Int, col: inout Int) -> (starts: [Int], widest: Int) {
        var out: [Int] = [], widest = 0
        var buf = [unichar](repeating: 0, count: 65536)
        var done = 0
        while done < s.length {
            let len = min(buf.count, s.length - done)
            s.getCharacters(&buf, range: NSRange(location: done, length: len))
            for i in 0..<len {
                switch buf[i] {
                case 10: widest = max(widest, col); col = 0; out.append(base + done + i + 1)
                case 9: col += tab - col % tab
                case 0..<0x80: col += 1
                default: col += 2
                }
            }
            done += len
        }
        return (out, max(widest, col))
    }

    /// Not valid UTF-8: the text on screen is not the file, so it must never be saved.
    func markInvalid() { markReadOnly("not valid UTF-8") }

    /// The text on screen is not (all of) the file: show it, never edit it, never save it. The first reason stays.
    func markReadOnly(_ why: String) {
        if readOnlyReason == nil { readOnlyReason = why }
        textView.isEditable = false
    }

    /// Append the rest of the file one slice at a time, one in flight, read with plain reads (no mmap: a file that
    /// shrinks mid-load just ends early). `carry` is what the first chunk read past its last newline.
    /// The view is read-only until done.
    /// ponytail: a line cut by the first chunk without a newline starts the width count at 0.
    func stream(_ fh: FileHandle, carry first: Data, readSoFar: Int, done: @escaping () -> Void) {
        loaded = false
        loading = true
        textView.isEditable = false
        _ = starts // make sure the cache exists, slices extend it
        let q = DispatchQueue(label: "lide.load", qos: .userInitiated)
        var carry = first, base = textView.textStorage!.length, col = 0, total = readSoFar
        let tab = Prefs.tabSize
        func finish() {
            try? fh.close()
            loading = false
            textView.isEditable = readOnlyReason == nil
            loaded = true
            done()
        }
        func next() {
            q.async {
                var more = Data(), failed = false, capped = false
                do { more = try fh.read(upToCount: Doc.slice) ?? Data() } catch { failed = true }
                total += more.count
                if total > Doc.maxFile { more = Data(more.prefix(max(0, more.count - (total - Doc.maxFile)))); capped = true } // a file that grew past the cap
                let buf = carry + more
                let eof = more.isEmpty || failed || capped
                let end = eof ? buf.count : Doc.cutEnd(buf)
                let piece = Data(buf.prefix(end))
                carry = Data(buf.suffix(from: buf.startIndex + end))
                let (s, valid) = Doc.decode(piece)
                let (offs, w) = Doc.scan(s, base: base, tab: tab, col: &col)
                base += s.length
                DispatchQueue.main.async { [self] in
                    guard !cancelled else { try? fh.close(); return }
                    if !valid { markInvalid() }
                    if failed { markReadOnly("cut short by a read error") }
                    if capped { markReadOnly("larger than \(Doc.maxFile >> 20) MB, only the start is shown") }
                    if s.length > 0 {
                        let ts = textView.textStorage!
                        ts.beginEditing()
                        ts.append(NSAttributedString(string: s as String, attributes: baseAttrs))
                        ts.endEditing()
                        startsCache?.starts.append(contentsOf: offs)
                        if w > widestLine { widestLine = w; fitWidth() }
                        gutter?.updateThickness()
                    }
                    if eof { finish() } else { next() }
                }
            }
        }
        next()
    }
}
