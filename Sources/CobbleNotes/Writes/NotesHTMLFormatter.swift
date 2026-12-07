import Foundation

enum NotesHTMLFormatter {
    static func body(title: String?, text: String?, html: String?) -> String {
        let heading = title.map { "<div><b>\(escape($0))</b></div>" } ?? ""
        if let html {
            guard let title else { return html }
            return titledHTML(html, title: title, heading: heading)
        }
        guard let text else { return heading }
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        if let title, lines.first == title { lines.removeFirst() }
        return heading + lines.map { "<div>\($0.isEmpty ? "<br>" : escape($0))</div>" }.joined()
    }

    private static func titledHTML(_ html: String, title: String, heading: String) -> String {
        let options: XMLNode.Options = [.documentTidyHTML, .nodeLoadExternalEntitiesNever]
        guard let document = try? XMLDocument(xmlString: html, options: options),
              let body = document.rootElement()?.elements(forName: "body").first else { return heading + html }
        var firstLine = ""
        for node in body.children ?? [] where collectFirstLine(node, into: &firstLine) { break }
        if firstLine.trimmingCharacters(in: .whitespacesAndNewlines) == title { return html }
        // Keep the heading inside the HTML body even when the caller supplied a complete document.
        if let element = try? XMLElement(xmlString: heading) { body.insertChild(element, at: 0) }
        return document.rootElement()?.xmlString ?? (heading + html)
    }

    /// Stop at the first visible block boundary or explicit line break, joining inline emphasis runs.
    private static func collectFirstLine(_ node: XMLNode, into line: inout String) -> Bool {
        if node.kind == .text {
            line += node.stringValue ?? ""
            return false
        }
        guard node.kind == .element else { return false }
        let name = node.localName?.lowercased() ?? ""
        if name == "br" { return true }
        let block = ["div", "p", "h1", "h2", "h3", "h4", "h5", "h6", "li", "pre"].contains(name)
        if block && !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        for child in node.children ?? [] where collectFirstLine(child, into: &line) { return true }
        return block && !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
