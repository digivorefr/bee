import Foundation

public struct HeaderEntry: Hashable, Sendable, Codable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

public extension [HeaderEntry] {
    /// First value of the header with the given name, case-insensitively.
    func value(of name: String) -> String? {
        first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// The media type of `Content-Type` without its parameters, lowercased, e.g. "application/json".
    var mimeType: String? {
        value(of: "Content-Type")?
            .split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
    }
}

public enum ResolvedBody: Hashable, Sendable {
    case none
    case data(Data)
    /// Streamed from disk (binary mode).
    case file(URL)
}

/// A request with every placeholder replaced, ready for the transport. Holds real secret values:
/// never persist it, never log it. Use `Redactor` before showing any part of it.
public struct ResolvedRequest: Hashable, Sendable {
    public var method: String
    public var url: URL
    public var headers: [HeaderEntry]
    public var body: ResolvedBody
    public var timeout: TimeInterval
    public var followRedirects: Bool
    public var verifyTLS: Bool
    /// The headers that carry a secret or a credential, by lowercased name: a redirect to another origin
    /// does not take them along.
    public var credentialHeaders: Set<String>
    /// True when a redirect to another origin is not followed at all (a send an agent asked for).
    public var staysOnOrigin: Bool

    public init(
        method: String, url: URL, headers: [HeaderEntry] = [], body: ResolvedBody = .none,
        timeout: TimeInterval = 30, followRedirects: Bool = true, verifyTLS: Bool = true,
        credentialHeaders: Set<String> = [], staysOnOrigin: Bool = false
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
        self.followRedirects = followRedirects
        self.verifyTLS = verifyTLS
        self.credentialHeaders = credentialHeaders
        self.staysOnOrigin = staysOnOrigin
    }
}

// MARK: - Response

/// Durations in seconds; `nil` when the phase did not happen (reused connection) or is unknown.
public struct ResponseTimings: Hashable, Sendable, Codable {
    public var dns: TimeInterval?
    public var connect: TimeInterval?
    public var tls: TimeInterval?
    /// From request sent to first response byte.
    public var firstByte: TimeInterval?
    public var download: TimeInterval?

    public init(
        dns: TimeInterval? = nil, connect: TimeInterval? = nil, tls: TimeInterval? = nil,
        firstByte: TimeInterval? = nil, download: TimeInterval? = nil
    ) {
        self.dns = dns
        self.connect = connect
        self.tls = tls
        self.firstByte = firstByte
        self.download = download
    }
}

public struct HTTPResponse: Hashable, Sendable {
    public var statusCode: Int
    /// Reason phrase, e.g. "OK", "Not Found".
    public var statusText: String
    /// e.g. "HTTP/2".
    public var httpVersion: String
    public var headers: [HeaderEntry]
    public var body: Data
    /// Total wall-clock duration in seconds.
    public var duration: TimeInterval
    public var timings: ResponseTimings
    public var finalURL: URL?
    public var remoteAddress: String?

    public init(
        statusCode: Int, statusText: String = "", httpVersion: String = "", headers: [HeaderEntry] = [],
        body: Data = Data(), duration: TimeInterval = 0, timings: ResponseTimings = ResponseTimings(),
        finalURL: URL? = nil, remoteAddress: String? = nil
    ) {
        self.statusCode = statusCode
        self.statusText = statusText
        self.httpVersion = httpVersion
        self.headers = headers
        self.body = body
        self.duration = duration
        self.timings = timings
        self.finalURL = finalURL
        self.remoteAddress = remoteAddress
    }

    public var size: Int { body.count }

    /// First header value with the given name, case-insensitively.
    public func header(_ name: String) -> String? { headers.value(of: name) }

    /// Media type without parameters, lowercased, e.g. "application/json".
    public var mimeType: String? { headers.mimeType }

    public var isJSON: Bool {
        guard let mimeType else { return false }
        return mimeType == "application/json" || mimeType.hasSuffix("+json")
    }

    /// The body decoded as text (UTF-8, then Latin-1 as a lossless fallback).
    public var text: String {
        String(data: body, encoding: .utf8) ?? String(decoding: body, as: UTF8.self)
    }
}
