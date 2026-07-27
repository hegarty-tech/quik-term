import Foundation

/// Just enough HTTP/1.1 to serve a handful of static files and accept a
/// WebSocket upgrade. Bodies are ignored (GET-only server).
struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]

    static func parse(_ raw: Data) -> HTTPRequest? {
        guard let headerEnd = raw.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: raw[..<headerEnd.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        let target = String(requestLine[1])
        let path = target.split(separator: "?", maxSplits: 1)[0]
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        return HTTPRequest(method: String(requestLine[0]),
                           path: String(path), headers: headers)
    }
}
