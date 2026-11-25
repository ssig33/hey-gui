import Foundation

/// A node of a parsed HTML fragment.
final class HTMLNode {
    enum Kind { case element, text }

    let kind: Kind
    /// Lowercased tag name of an element.
    let name: String
    let attributes: [String: String]
    /// Decoded text of a text node.
    let text: String
    fileprivate(set) var children: [HTMLNode] = []

    init(element name: String, attributes: [String: String] = [:]) {
        kind = .element
        self.name = name
        self.attributes = attributes
        text = ""
    }

    init(text: String) {
        kind = .text
        name = ""
        attributes = [:]
        self.text = text
    }
}

/// A small, forgiving HTML parser: it builds a tree from tags and text, closes elements HTML
/// leaves open, and ignores end tags that close nothing.
enum HTMLParser {
    private static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
    ]
    private static let rawTextElements: Set<String> = ["script", "style", "title", "textarea"]
    /// Elements whose start closes an open <p>.
    private static let closesParagraph: Set<String> = [
        "p", "div", "ul", "ol", "table", "blockquote", "pre", "h1", "h2", "h3", "h4", "h5", "h6", "hr",
        "section", "article", "header", "footer", "figure", "dl", "center", "address",
    ]
    /// Elements whose start closes an open element of the same group, up to a boundary.
    private static let implicitClose: [String: (closes: Set<String>, boundary: Set<String>)] = [
        "li": (["li"], ["ul", "ol"]),
        "dt": (["dt", "dd"], ["dl"]),
        "dd": (["dt", "dd"], ["dl"]),
        "tr": (["tr", "td", "th"], ["table", "tbody", "thead", "tfoot"]),
        "td": (["td", "th"], ["tr", "table"]),
        "th": (["td", "th"], ["tr", "table"]),
        "option": (["option"], ["select"]),
    ]

    /// Parses an HTML fragment into the children of a <body> element.
    static func parse(_ html: String) -> HTMLNode {
        let bytes = Array(html.utf8)
        let root = HTMLNode(element: "body")
        var stack = [root]
        var i = 0

        func string(_ range: Range<Int>) -> String {
            String(decoding: bytes[range], as: UTF8.self)
        }
        func isLetter(_ c: UInt8) -> Bool { (c | 0x20) >= 0x61 && (c | 0x20) <= 0x7a }
        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d || c == 0x0c }
        /// The index after the first occurrence of `needle` from `from`, or the end.
        func skip(past needle: [UInt8], from: Int) -> Int {
            var j = from
            while j + needle.count <= bytes.count {
                if bytes[j..<j + needle.count].elementsEqual(needle) { return j + needle.count }
                j += 1
            }
            return bytes.count
        }
        func appendText(_ text: String) {
            guard !text.isEmpty else { return }
            stack.last!.children.append(HTMLNode(text: HTMLBody.decodeEntities(text)))
        }
        func close(_ name: String) {
            if let index = stack.lastIndex(where: { $0.name == name }), index > 0 {
                stack.removeSubrange(index...)
            }
        }

        while i < bytes.count {
            guard bytes[i] == UInt8(ascii: "<"), i + 1 < bytes.count else {
                let start = i
                i += 1
                while i < bytes.count && bytes[i] != UInt8(ascii: "<") { i += 1 }
                appendText(string(start..<i))
                continue
            }
            let next = bytes[i + 1]
            if next == UInt8(ascii: "!") {
                i = bytes[i...].starts(with: Array("<!--".utf8)) ? skip(past: Array("-->".utf8), from: i + 4)
                    : skip(past: [UInt8(ascii: ">")], from: i)
                continue
            }
            if next == UInt8(ascii: "?") {
                i = skip(past: [UInt8(ascii: ">")], from: i)
                continue
            }
            if next == UInt8(ascii: "/") {
                var j = i + 2
                while j < bytes.count && !isSpace(bytes[j]) && bytes[j] != UInt8(ascii: ">") { j += 1 }
                let name = string(i + 2..<j).lowercased()
                i = skip(past: [UInt8(ascii: ">")], from: j)
                close(name)
                continue
            }
            guard isLetter(next) else {
                appendText("<")
                i += 1
                continue
            }

            // A start tag: its name, then attributes up to > or />.
            var j = i + 1
            while j < bytes.count && !isSpace(bytes[j]) && bytes[j] != UInt8(ascii: ">") && bytes[j] != UInt8(ascii: "/") { j += 1 }
            let name = string(i + 1..<j).lowercased()
            var attributes: [String: String] = [:]
            var selfClosing = false
            while j < bytes.count {
                while j < bytes.count && isSpace(bytes[j]) { j += 1 }
                guard j < bytes.count else { break }
                if bytes[j] == UInt8(ascii: ">") { j += 1; break }
                if bytes[j] == UInt8(ascii: "/") { selfClosing = true; j += 1; continue }
                let nameStart = j
                while j < bytes.count && !isSpace(bytes[j]) && ![UInt8(ascii: "="), UInt8(ascii: ">"), UInt8(ascii: "/")].contains(bytes[j]) { j += 1 }
                let key = string(nameStart..<j).lowercased()
                while j < bytes.count && isSpace(bytes[j]) { j += 1 }
                var value = ""
                if j < bytes.count && bytes[j] == UInt8(ascii: "=") {
                    j += 1
                    while j < bytes.count && isSpace(bytes[j]) { j += 1 }
                    if j < bytes.count && (bytes[j] == UInt8(ascii: "\"") || bytes[j] == UInt8(ascii: "'")) {
                        let quote = bytes[j]
                        let valueStart = j + 1
                        j = valueStart
                        while j < bytes.count && bytes[j] != quote { j += 1 }
                        value = string(valueStart..<j)
                        j = min(j + 1, bytes.count)
                    } else {
                        let valueStart = j
                        while j < bytes.count && !isSpace(bytes[j]) && bytes[j] != UInt8(ascii: ">") { j += 1 }
                        value = string(valueStart..<j)
                    }
                }
                if !key.isEmpty && attributes[key] == nil { attributes[key] = HTMLBody.decodeEntities(value) }
                if key.isEmpty { j += 1 }
            }
            i = j

            if closesParagraph.contains(name), stack.count > 1, stack.last!.name == "p" {
                stack.removeLast()
            }
            if let rule = implicitClose[name] {
                for index in stack.indices.reversed() where index > 0 {
                    let open = stack[index].name
                    if rule.boundary.contains(open) { break }
                    if rule.closes.contains(open) {
                        stack.removeSubrange(index...)
                        break
                    }
                }
            }
            let element = HTMLNode(element: name, attributes: attributes)
            stack.last!.children.append(element)
            if rawTextElements.contains(name) {
                // Raw text runs to the matching end tag; it is kept undecoded.
                let end = Array("</\(name)".utf8)
                var k = i
                while k + end.count <= bytes.count {
                    if bytes[k..<k + end.count].elementsEqual(end, by: { $0 | 0x20 == $1 | 0x20 }) { break }
                    k += 1
                }
                let textEnd = min(k, bytes.count)
                element.children.append(HTMLNode(text: string(i..<textEnd)))
                i = textEnd < bytes.count ? skip(past: [UInt8(ascii: ">")], from: textEnd) : bytes.count
            } else if !selfClosing && !voidElements.contains(name) {
                stack.append(element)
            }
        }
        return root
    }
}
