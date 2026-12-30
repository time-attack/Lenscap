import AppKit
import CryptoKit
import Security
import UniformTypeIdentifiers

/// Secrets for upload destinations live in the login Keychain, never in UserDefaults.
enum UploadKeychain {
    private static let service = "com.sinamatian.lenscap.upload"

    static func get(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @discardableResult
    static func set(_ value: String?, for account: String) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return true }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static let s3Secret = "s3-secret-access-key"
    static let httpAuthHeader = "http-authorization-header"
}

enum UploadError: LocalizedError {
    case notConfigured, badConfig(String), http(Int, String)
    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Upload isn't set up. Open Settings → Upload."
        case .badConfig(let s): return s
        case .http(let c, let b): return "Server returned \(c)\(b.isEmpty ? "" : ": " + b.prefix(120))"
        }
    }
}

/// Optional "cloud" sharing: send a capture to your own HTTP endpoint or S3-compatible bucket and copy the link.
@MainActor
enum Uploader {
    static var isConfigured: Bool { ["http", "s3"].contains(Prefs.string(PrefKey.uploadKind)) }

    /// Upload a file, copy the resulting link and show a HUD. Safe to call from any UI action.
    static func upload(_ url: URL) {
        guard isConfigured else {
            HUD.show("Set up uploads in Settings → Upload", symbol: "icloud.slash", duration: 2.5)
            return
        }
        HUD.show("Uploading…", symbol: "icloud.and.arrow.up", duration: 30)
        Task {
            do {
                let link = try await perform(url)
                Output.copyText(link)
                HUD.show("Link copied", symbol: "link")
            } catch {
                HUD.show("Upload failed: \(error.localizedDescription)", symbol: "exclamationmark.icloud", duration: 3.5)
            }
        }
    }

    static func upload(image: CGImage, name: String = "Lenscap.png") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LenscapUpload-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent(name)
        if Output.write(image, to: u) { upload(u) } else { HUD.show("Couldn't prepare upload", symbol: "exclamationmark.triangle") }
    }

    static func objectName(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if Prefs.bool(PrefKey.uploadRandomNames) {
            let alphabet = Array("abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
            return String((0..<10).map { _ in alphabet.randomElement()! }) + (ext.isEmpty ? "" : ".\(ext)")
        }
        return url.lastPathComponent
    }

    static func mime(_ url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// Upload with progress (0...1) and completion (share link or nil). Copies the link and shows feedback.
    static func upload(_ url: URL, progress: ((Double) -> Void)?, completion: @escaping (URL?) -> Void) {
        guard isConfigured else {
            HUD.show("Set up uploads in Settings → Upload", symbol: "icloud.slash", duration: 2.5)
            completion(nil)
            return
        }
        Task {
            do {
                let link = try await perform(url, progress: progress)
                Output.copyText(link)
                completion(URL(string: link))
            } catch {
                HUD.show("Upload failed: \(error.localizedDescription)", symbol: "exclamationmark.icloud", duration: 3.5)
                completion(nil)
            }
        }
    }

    static func perform(_ url: URL, progress: ((Double) -> Void)? = nil) async throws -> String {
        let data = try Data(contentsOf: url)
        let delegate = UploadProgressDelegate(progress)
        switch Prefs.string(PrefKey.uploadKind) {
        case "http": return try await uploadHTTP(data: data, fileURL: url, delegate: delegate)
        case "s3": return try await uploadS3(data: data, fileURL: url, delegate: delegate)
        default: throw UploadError.notConfigured
        }
    }

    // MARK: Generic HTTP

    private static func uploadHTTP(data: Data, fileURL: URL, delegate: UploadProgressDelegate) async throws -> String {
        let name = objectName(for: fileURL)
        var raw = Prefs.string(PrefKey.uploadHTTPURL).trimmingCharacters(in: .whitespaces)
        raw = raw.replacingOccurrences(of: "{filename}", with: name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name)
        guard let endpoint = URL(string: raw), endpoint.scheme?.hasPrefix("http") == true else {
            throw UploadError.badConfig("Upload URL is invalid")
        }
        let method = Prefs.string(PrefKey.uploadHTTPMethod) == "POST" ? "POST" : "PUT"
        var req = URLRequest(url: endpoint)
        req.httpMethod = method
        req.timeoutInterval = 120
        if let auth = UploadKeychain.get(UploadKeychain.httpAuthHeader), !auth.isEmpty {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        let body: Data
        if method == "POST" {
            let boundary = "LenscapBoundary\(UUID().uuidString)"
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var b = Data()
            let field = Prefs.string(PrefKey.uploadHTTPField).isEmpty ? "file" : Prefs.string(PrefKey.uploadHTTPField)
            b.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"\(name)\"\r\nContent-Type: \(mime(fileURL))\r\n\r\n".utf8))
            b.append(data)
            b.append(Data("\r\n--\(boundary)--\r\n".utf8))
            body = b
        } else {
            req.setValue(mime(fileURL), forHTTPHeaderField: "Content-Type")
            body = data
        }
        let (respData, resp) = try await URLSession.shared.upload(for: req, from: body, delegate: delegate)
        let http = resp as? HTTPURLResponse
        let text = String(data: respData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let code = http?.statusCode, (200..<300).contains(code) else { throw UploadError.http(http?.statusCode ?? -1, text) }
        return extractLink(from: respData, text: text, fallback: http?.url ?? endpoint)
    }

    /// Find the share link in a response: a configured JSON key (dot path), else a bare URL body, else common keys, else the request URL.
    static func extractLink(from data: Data, text: String, fallback: URL) -> String {
        let key = Prefs.string(PrefKey.uploadHTTPResponseKey).trimmingCharacters(in: .whitespaces)
        if let json = try? JSONSerialization.jsonObject(with: data) {
            let paths = key.isEmpty ? ["url", "link", "data.url", "data.link", "file.url"] : [key]
            for p in paths {
                var cur: Any? = json
                for part in p.split(separator: ".") { cur = (cur as? [String: Any])?[String(part)] }
                if let s = cur as? String, !s.isEmpty { return s }
            }
        }
        if text.hasPrefix("http"), !text.contains("\n"), text.count < 2048 { return text }
        return fallback.absoluteString
    }

    // MARK: S3-compatible (AWS Signature V4)

    private static func uploadS3(data: Data, fileURL: URL, delegate: UploadProgressDelegate) async throws -> String {
        let bucket = Prefs.string(PrefKey.uploadS3Bucket).trimmingCharacters(in: .whitespaces)
        let region = Prefs.string(PrefKey.uploadS3Region).isEmpty ? "us-east-1" : Prefs.string(PrefKey.uploadS3Region)
        let access = Prefs.string(PrefKey.uploadS3AccessKey).trimmingCharacters(in: .whitespaces)
        guard !bucket.isEmpty, !access.isEmpty, let secret = UploadKeychain.get(UploadKeychain.s3Secret), !secret.isEmpty else {
            throw UploadError.badConfig("S3 bucket, access key and secret are required")
        }
        var endpoint = Prefs.string(PrefKey.uploadS3Endpoint).trimmingCharacters(in: .whitespaces)
        if endpoint.isEmpty { endpoint = "https://s3.\(region).amazonaws.com" }
        if endpoint.hasSuffix("/") { endpoint.removeLast() }
        guard let base = URL(string: endpoint), let host = base.host, base.scheme != nil else { throw UploadError.badConfig("S3 endpoint is invalid") }

        var prefix = Prefs.string(PrefKey.uploadS3Prefix).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if !prefix.isEmpty { prefix += "/" }
        let key = prefix + objectName(for: fileURL)
        let encodedKey = key.split(separator: "/", omittingEmptySubsequences: false).map { S3Sig.uriEncode(String($0)) }.joined(separator: "/")
        let pathStyle = Prefs.bool(PrefKey.uploadS3PathStyle)
        let reqHost = pathStyle ? host + (base.port.map { ":\($0)" } ?? "") : "\(bucket).\(host)" + (base.port.map { ":\($0)" } ?? "")
        let path = pathStyle ? "/\(S3Sig.uriEncode(bucket))/\(encodedKey)" : "/\(encodedKey)"
        guard let url = URL(string: "\(base.scheme!)://\(reqHost)\(path)") else { throw UploadError.badConfig("Couldn't build S3 URL") }

        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.timeoutInterval = 180
        let contentType = mime(fileURL)
        let signed = S3Sig.sign(method: "PUT", host: reqHost, path: path, payload: data, contentType: contentType,
                                region: region, accessKey: access, secretKey: secret, date: Date())
        for (k, v) in signed { req.setValue(v, forHTTPHeaderField: k) }
        let (respData, resp) = try await URLSession.shared.upload(for: req, from: data, delegate: delegate)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            throw UploadError.http(code, String(data: respData, encoding: .utf8) ?? "")
        }
        var publicBase = Prefs.string(PrefKey.uploadS3PublicBase).trimmingCharacters(in: .whitespaces)
        if publicBase.isEmpty { return url.absoluteString }
        if publicBase.hasSuffix("/") { publicBase.removeLast() }
        return "\(publicBase)/\(encodedKey)"
    }
}

final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let handler: ((Double) -> Void)?
    init(_ h: ((Double) -> Void)?) { handler = h }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let handler, totalBytesExpectedToSend > 0 else { return }
        let f = Double(totalBytesSent) / Double(totalBytesExpectedToSend)
        DispatchQueue.main.async { handler(min(1, max(0, f))) }
    }
}

/// Minimal AWS SigV4 for a single-part PUT.
enum S3Sig {
    static func uriEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func hex(_ d: some Sequence<UInt8>) -> String { d.map { String(format: "%02x", $0) }.joined() }
    static func sha256(_ d: Data) -> String { hex(SHA256.hash(data: d)) }
    static func hmac(_ key: Data, _ msg: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: SymmetricKey(data: key)))
    }

    /// Returns the headers to set on the request (Authorization, x-amz-date, x-amz-content-sha256, Content-Type).
    static func sign(method: String, host: String, path: String, payload: Data, contentType: String,
                     region: String, accessKey: String, secretKey: String, date: Date) -> [String: String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let amzDate = f.string(from: date)
        let day = String(amzDate.prefix(8))
        let payloadHash = sha256(payload)
        let headers: [(String, String)] = [("content-type", contentType), ("host", host),
                                           ("x-amz-content-sha256", payloadHash), ("x-amz-date", amzDate)]
        let canonicalHeaders = headers.map { "\($0.0):\($0.1)\n" }.joined()
        let signedHeaders = headers.map(\.0).joined(separator: ";")
        let canonical = [method, path, "", canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
        let scope = "\(day)/\(region)/s3/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", amzDate, scope, sha256(Data(canonical.utf8))].joined(separator: "\n")
        var k = hmac(Data("AWS4\(secretKey)".utf8), day)
        k = hmac(k, region); k = hmac(k, "s3"); k = hmac(k, "aws4_request")
        let signature = hex(hmac(k, toSign))
        return [
            "Authorization": "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)",
            "x-amz-date": amzDate,
            "x-amz-content-sha256": payloadHash,
            "Content-Type": contentType,
        ]
    }

    /// Known-answer check: AWS's documented signing-key derivation example (secret wJalr…, 20120215, us-east-1, iam).
    static func selfTest() -> Bool {
        var k = hmac(Data("AWS4wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY".utf8), "20120215")
        k = hmac(k, "us-east-1"); k = hmac(k, "iam"); k = hmac(k, "aws4_request")
        return hex(k) == "f4780e2d9f65fa895f9c67b32ce1baf0b0d8a43505a000a1a9e090d414db404d"
    }
}
