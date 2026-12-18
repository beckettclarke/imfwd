import Foundation

public struct PairingResult: Codable, Sendable {
    public let workerUrl: String
    public let uploadKey: String
}

public enum PairingError: Error, CustomStringConvertible {
    case rejected(String)

    public var description: String {
        switch self {
        case .rejected(let message): return message
        }
    }
}

/// Turns a six-digit code from the setup website into a working deployment.
///
/// The hub provisions the Worker and hands back its URL plus an upload key.
/// Nothing else is needed: the frontend lives on GitHub Pages, so there is no
/// app shell to publish from here.
public enum Pairing {
    public static func redeem(code: String, hub: URL = Hub.url) throws -> PairingResult {
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else {
            throw PairingError.rejected("Enter the six-digit code from the setup page.")
        }

        var request = URLRequest(url: hub.appendingPathComponent("api/redeem"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["code": digits])
        request.timeoutInterval = 30

        let (data, status) = try send(request)
        let body = try JSONDecoder().decode([String: String].self, from: data)

        guard (200..<300).contains(status) else {
            throw PairingError.rejected(body["error"] ?? "The hub rejected that code.")
        }

        guard let workerUrl = body["workerUrl"], let uploadKey = body["uploadKey"] else {
            throw PairingError.rejected("The hub returned an incomplete response.")
        }

        let config = UploadConfig(workerUrl: workerUrl, uploadKey: uploadKey)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: UploadConfig.defaultURL, options: .atomic)

        return PairingResult(workerUrl: workerUrl, uploadKey: uploadKey)
    }

    private static func send(_ request: URLRequest) throws -> (Data, Int) {
        let semaphore = DispatchSemaphore(value: 0)
        var payload = Data()
        var status = 0
        var failure: Error?

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                failure = error
            } else {
                payload = data ?? Data()
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
            }
            semaphore.signal()
        }.resume()
        semaphore.wait()

        if let failure { throw failure }
        return (payload, status)
    }
}
