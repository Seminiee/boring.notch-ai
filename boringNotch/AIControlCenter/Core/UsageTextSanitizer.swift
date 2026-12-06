//
//  UsageTextSanitizer.swift
//  boringNotch – AI Control Center
//
//  Free-form text from external tools (e.g. CodexBar error messages) may contain account
//  identifiers, local paths or credentials. Everything shown in the UI or kept in state passes
//  through here first.
//

import Foundation

enum UsageTextSanitizer {
    static let maxLength = 160

    /// Same rules as scripts/redact.pl. Errs on the side of removing too much: once an absolute
    /// path starts, the rest of the text is dropped (paths may contain spaces).
    private static let rules: [(pattern: String, template: String)] = [
        // e-mail addresses
        (#"[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}"#, "<email>"),
        // HTTP-style credential headers: drop the whole value
        // (plain "Cookie: …" or JSON-quoted "\"Cookie\":\"…\""; the rest of the line is dropped)
        (#"(?:\\*["'])?\b(set-cookie|cookie|proxy-authorization|authorization)\b(?:\\*["'])?\s*[:=].*$"#, "$1: <redacted>"),
        // "Bearer <token>"
        (#"\bBearer\s+\S+"#, "Bearer <redacted>"),
        // key=value / key: value / "key":"value" for secret-looking keys (quotes optional on both sides)
        // (also compound names like DB_PASSWORD / accessToken, and whole quoted values)
        (#"\b([A-Za-z0-9_\-]*(?:access_?token|refresh_?token|id_?token|client_?secret|api[_\-]?key|token|secret|password|passwd|cookie|session(?:key|_key|_token|id)?|sid))(?:\\*["'])?\s*[:=]\s*(?:\\*"[^"\\]*(?:\\.[^"\\]*)*\\*"|\\*'[^']*\\*'|[^"'\s,;}&]+)"#, "$1=<redacted>"),
        // provider key prefixes (sk-…, sk-ant-…, ghp_…, AIza…)
        (#"\b(sk-[A-Za-z0-9_\-]{6,}|ghp_[A-Za-z0-9]{16,}|AIza[0-9A-Za-z_\-]{20,})"#, "<redacted>"),
        // an absolute path and everything after it ("Asia/Seoul", "1/2" are not paths)
        (#"(?<![A-Za-z0-9._\-])~?/(?=[^\s/]).*$"#, "<path…>"),
        // long opaque runs (JWTs, base64, hex ids)
        (#"[A-Za-z0-9_\-+/=.]{32,}"#, "<redacted>"),
    ]

    static func sanitize(_ text: String) -> String {
        var result = text
        for rule in rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: [.caseInsensitive, .anchorsMatchLines]) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: rule.template)
        }
        // Single line, collapsed whitespace.
        result = result
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if result.count > maxLength {
            result = String(result.prefix(maxLength - 1)) + "…"
        }
        return result
    }
}

extension QuotaFetchError {
    /// Same error with any free-form text passed through `UsageTextSanitizer`.
    var sanitized: QuotaFetchError {
        switch self {
        case .authRequired(let message): return .authRequired(message.map(UsageTextSanitizer.sanitize))
        case .unsupported(let message): return .unsupported(message.map(UsageTextSanitizer.sanitize))
        case .invalidResponse(let message): return .invalidResponse(UsageTextSanitizer.sanitize(message))
        case .providerFailure(let message): return .providerFailure(UsageTextSanitizer.sanitize(message))
        case .cliNotInstalled, .timeout, .cancelled: return self
        }
    }
}
