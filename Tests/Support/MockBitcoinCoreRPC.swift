import Foundation

enum MockBitcoinCoreRPC {
    static func make(
        directory: URL,
        network: BitcoinCoreNetwork = .mainnet,
        port: Int = 8332,
        body:
            @escaping @Sendable (BitcoinCoreRPC.Method) async throws -> (status: Int, result: Data)
    ) throws -> BitcoinCoreRPC {
        let cookie = network.cookieURL(in: directory)
        try FileManager.default.createDirectory(
            at: cookie.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "__cookie__:test-secret\n".write(to: cookie, atomically: true, encoding: .utf8)
        return BitcoinCoreRPC(cookieURL: cookie, port: port) { request in
            precondition(request.url?.host == "127.0.0.1" && request.url?.port == port)
            precondition(request.httpMethod == "POST")
            let token = Data("__cookie__:test-secret".utf8).base64EncodedString()
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Basic \(token)")
            let json = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let id = json["method"] as! String
            precondition(json["id"] as? String == id)
            precondition((json["params"] as? [String])?.isEmpty == true)
            let (status, result) = try await body(BitcoinCoreRPC.Method(rawValue: id)!)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"])!
            return (result, response)
        }
    }

    static func reply(_ method: BitcoinCoreRPC.Method, result: String) -> (Int, Data) {
        (200, Data("{\"id\":\"\(method.rawValue)\",\"result\":\(result),\"error\":null}".utf8))
    }
}
