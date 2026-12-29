import Foundation

/// The suite's timestamps: ISO 8601 (`2026-12-26T10:00:00Z`), the notes app's `2026-12-20 10:00:00+00`, a mail Date line.
enum HearthDate {
    static func parse(_ s: String?) -> Date? {
        guard let s, !s.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        for f in ["yyyy-MM-dd HH:mm:ssXXXXX", "yyyy-MM-dd HH:mm:ssX", "yyyy-MM-dd HH:mm:ss.SSSSSSX", "EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z"] {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = f
            if let d = df.date(from: s) { return d }
        }
        return nil
    }

    /// Today: the time; this year: the day; else the date.
    static func short(_ s: String?) -> String {
        guard let d = parse(s) else { return s ?? "" }
        let cal = Calendar.current
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDate(d, equalTo: .now, toGranularity: .year) { return d.formatted(.dateTime.month(.abbreviated).day()) }
        return d.formatted(date: .numeric, time: .omitted)
    }

    static func long(_ s: String?) -> String {
        guard let d = parse(s) else { return s ?? "" }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
}

enum Bytes {
    static func format(_ n: Int64?) -> String {
        guard let n else { return "" }
        return ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}

/// `Ann Example <ann@example.org>` -> `Ann Example`; a bare address stays.
enum Addresses {
    static func displayName(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "" }
        if let lt = s.firstIndex(of: "<") {
            let name = s[..<lt].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            if !name.isEmpty { return name }
            return String(s[s.index(after: lt)...].prefix { $0 != ">" })
        }
        return s
    }

    static func address(_ s: String?) -> String? {
        guard let s else { return nil }
        if let lt = s.firstIndex(of: "<") { return String(s[s.index(after: lt)...].prefix { $0 != ">" }) }
        return s.contains("@") ? s.trimmingCharacters(in: .whitespaces) : nil
    }

    /// "a@x.org, b@y.org; c@z.org" -> three addresses.
    static func split(_ s: String) -> [String] {
        s.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

enum Files {
    /// Documents/Downloads: shown in the Files app (UIFileSharingEnabled).
    static var downloads: URL {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:\0")
        let cleaned = s.components(separatedBy: bad).joined(separator: "_")
        return cleaned.isEmpty ? "file" : cleaned
    }

    static func mimeType(for url: URL) -> String {
        UTTypeLookup.mime(url.pathExtension)
    }
}

import UniformTypeIdentifiers
enum UTTypeLookup {
    static func mime(_ ext: String) -> String {
        // a forwarded message: iOS knows .eml as a type of its own without a MIME type on some versions
        if ext.lowercased() == "eml" { return "message/rfc822" }
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }
    /// The file extension of a MIME type (`text/html` -> `html`), nil when iOS knows none.
    static func ext(_ mime: String) -> String? {
        let base = mime.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? mime
        return UTType(mimeType: base)?.preferredFilenameExtension
    }
}
