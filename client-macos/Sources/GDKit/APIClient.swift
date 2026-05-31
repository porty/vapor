import Foundation

/// Thin client for the server's read-only /api/v1 endpoints.
public struct APIClient: Sendable {
    public let baseURL: URL

    public init?(baseURLString: String) {
        guard let u = URL(string: baseURLString.trimmingCharacters(in: .whitespaces)),
              u.scheme != nil else { return nil }
        self.baseURL = u
    }

    public init(baseURL: URL) { self.baseURL = baseURL }

    private var apiBase: URL { baseURL.appendingPathComponent("api/v1") }

    public func catalog() async throws -> [CatalogEntry] {
        let url = apiBase.appendingPathComponent("catalog")
        let (data, resp) = try await URLSession.shared.data(from: url)
        try Self.ensureOK(resp)
        return try JSONDecoder().decode(Catalog.self, from: data).entries
    }

    public func entry(id: String) async throws -> CatalogEntry {
        let url = apiBase.appendingPathComponent("catalog").appendingPathComponent(id)
        let (data, resp) = try await URLSession.shared.data(from: url)
        try Self.ensureOK(resp)
        return try JSONDecoder().decode(CatalogEntry.self, from: data)
    }

    public func artifactURL(id: String) -> URL {
        apiBase.appendingPathComponent("artifacts").appendingPathComponent(id)
    }

    /// `path` is the server-relative media path from a CatalogEntry (e.g. "<id>/media/cover.png").
    public func mediaURL(path: String) -> URL {
        apiBase.appendingPathComponent("media").appendingPathComponent(path)
    }

    private static func ensureOK(_ resp: URLResponse) throws {
        guard let http = resp as? HTTPURLResponse else { throw GDError.http("no HTTP response") }
        guard (200...299).contains(http.statusCode) else {
            throw GDError.http("status \(http.statusCode)")
        }
    }
}
