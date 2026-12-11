import CryptoKit
import Foundation

public enum EvidenceTimestampProvider: String, CaseIterable, Identifiable, Sendable {
    case sectigo
    case dfn
    case freeTSA

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sectigo: "Sectigo"
        case .dfn: "DFN-PKI"
        case .freeTSA: "FreeTSA"
        }
    }

    public var endpoint: URL {
        switch self {
        case .sectigo: URL(string: "https://timestamp.sectigo.com")!
        case .dfn: URL(string: "https://zeitstempel.dfn.de")!
        case .freeTSA: URL(string: "https://freetsa.org/tsr")!
        }
    }

    public var host: String {
        endpoint.host ?? endpoint.absoluteString
    }

    var anchor: Data {
        switch self {
        case .sectigo: EvidenceTimestampService.sectigoAnchor
        case .dfn: EvidenceTimestampService.dfnAnchor
        case .freeTSA: EvidenceTimestampService.freeTSAAnchorData
        }
    }

    var anchorSHA256: String {
        Data(SHA256.hash(data: anchor)).evidenceHex
    }

    var reportAnchorSource: String {
        switch self {
        case .sectigo: "builtInSectigo"
        case .dfn: "builtInDFN"
        case .freeTSA: "builtInFreeTSA"
        }
    }

    var independentRootGuide: String {
        switch self {
        case .sectigo:
            "For Sectigo, obtain the USERTrust RSA Certification Authority root from macOS System Root Certificates or https://crt.sh/?q=e793c9b02fd8aa13e21c31228accb08119643b749c898964b1746d46c3d4cbd2."
        case .dfn:
            "For DFN-PKI, obtain DFN-Verein Community Root CA 2022 independently from https://www.pki.dfn.de/ (fingerprint 3cdc2c9e9e5a36cb5888fd1796cb912f846253b682c1b32057532033510c7bb6)."
        case .freeTSA:
            "For FreeTSA, obtain cacert.pem independently from https://www.freetsa.org/files/cacert.pem."
        }
    }

    static var allBuiltInAnchors: [Data] {
        allCases.map(\.anchor)
    }

    static func builtIn(matchingAnchorSHA256 sha256: String) -> EvidenceTimestampProvider? {
        allCases.first { $0.anchorSHA256 == sha256 }
    }
}

enum EvidenceTimestampService {
    // Source: macOS SystemRootCertificates.keychain — USERTrust RSA Certification Authority (2010–2038)
    // DER SHA-256: e793c9b02fd8aa13e21c31228accb08119643b749c898964b1746d46c3d4cbd2
    static let sectigoAnchor = Data(base64Encoded: userTrustRSAAnchor, options: .ignoreUnknownCharacters)!

    // Source: DFN-PKI — DFN-Verein Community Root CA 2022 (2022–2042)
    // DER SHA-256: 3cdc2c9e9e5a36cb5888fd1796cb912f846253b682c1b32057532033510c7bb6
    static let dfnAnchor = Data(base64Encoded: dfnCommunityRootAnchor, options: .ignoreUnknownCharacters)!

    // Source: https://www.freetsa.org/files/cacert.pem
    // DER SHA-256: a6379e7cecc05faa3cbf076013d745e327bbbaa38c0b9af22469d4701d18aabc
    static let freeTSAAnchorData = Data(base64Encoded: freeTSAAnchor, options: .ignoreUnknownCharacters)!

    static func response(for query: Data, provider: EvidenceTimestampProvider) async throws -> Data {
        try await post(
            query: query,
            to: provider.endpoint,
            timeoutSeconds: 20,
            authorization: nil,
            allowOctetStream: false
        )
    }

    static func response(for query: Data, customProvider: EvidenceCustomTSA, secret: String?) async throws -> Data {
        guard customProvider.endpointURL.scheme?.lowercased() == "https" else {
            throw EvidenceError.invalidService
        }
        let authorization = customProvider.authorizationHeader(secret: secret)
        guard customProvider.authMode == .none || authorization != nil else {
            throw EvidenceError.serviceCredentialUnavailable
        }
        return try await post(
            query: query,
            to: customProvider.endpointURL,
            timeoutSeconds: customProvider.timeoutSeconds,
            authorization: authorization,
            allowOctetStream: true
        )
    }

    private static func post(
        query: Data,
        to endpoint: URL,
        timeoutSeconds: Int,
        authorization: String?,
        allowOctetStream: Bool
    ) async throws -> Data {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.urlCredentialStorage = nil
        let timeout = TimeInterval(min(60, max(5, timeoutSeconds)))
        settings.timeoutIntervalForRequest = timeout
        settings.timeoutIntervalForResource = max(30, timeout + 10)

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = query
        request.setValue("application/timestamp-query", forHTTPHeaderField: "Content-Type")
        request.setValue("application/timestamp-reply", forHTTPHeaderField: "Accept")
        if let authorization {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }

        let delegate = BoundedNoRedirectDelegate(
            sizeLimit: EvidenceTimestampProtocol.maximumReplySize,
            allowOctetStream: allowOctetStream
        )
        let session = URLSession(configuration: settings, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(task: task, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel(task: task)
        }
    }

    /// Receives TSA responses in chunks while enforcing redirect rejection, MIME check, and byte size limit.
    private final class BoundedNoRedirectDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let sizeLimit: Int
        private let allowOctetStream: Bool
        private var continuation: CheckedContinuation<Data, Error>?
        private var reply = Data()
        private var rejectionError: Error?
        private var isCancelled = false

        init(sizeLimit: Int, allowOctetStream: Bool) {
            self.sizeLimit = sizeLimit
            self.allowOctetStream = allowOctetStream
        }

        func start(task: URLSessionDataTask, continuation: CheckedContinuation<Data, Error>) {
            lock.lock()
            if isCancelled {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            lock.unlock()
            task.resume()
        }

        func cancel(task: URLSessionDataTask) {
            lock.lock()
            isCancelled = true
            let cont = continuation
            continuation = nil
            lock.unlock()
            task.cancel()
            cont?.resume(throwing: CancellationError())
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            guard let http = response as? HTTPURLResponse else {
                reject(EvidenceError.malformedTimestamp, completionHandler: completionHandler)
                return
            }
            guard http.statusCode == 200 else {
                reject(EvidenceError.httpStatus(http.statusCode), completionHandler: completionHandler)
                return
            }
            let mime = http.mimeType?.lowercased()
            let validMIME = mime == "application/timestamp-reply"
                || (allowOctetStream && mime == "application/octet-stream")
            guard validMIME, http.expectedContentLength <= Int64(sizeLimit) else {
                reject(EvidenceError.malformedTimestamp, completionHandler: completionHandler)
                return
            }
            if http.expectedContentLength > 0 {
                lock.lock()
                reply.reserveCapacity(Int(http.expectedContentLength))
                lock.unlock()
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            let overflow = reply.count + data.count > sizeLimit
            if overflow {
                rejectionError = EvidenceError.malformedTimestamp
            } else {
                reply.append(data)
            }
            lock.unlock()
            if overflow {
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            guard let cont = continuation else {
                lock.unlock()
                return
            }
            continuation = nil
            let customError = rejectionError
            let payload = reply
            lock.unlock()

            if let customError {
                cont.resume(throwing: customError)
            } else if let error {
                cont.resume(throwing: error)
            } else {
                cont.resume(returning: payload)
            }
        }

        private func reject(
            _ error: Error,
            completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
        ) {
            lock.lock()
            rejectionError = error
            lock.unlock()
            completionHandler(.cancel)
        }
    }

    private static let userTrustRSAAnchor = """
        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
        Q+6IHdfGjjxDah2nGN59PRbxYvnKkKj9
        """

    private static let dfnCommunityRootAnchor = """
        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
        jM/huUU=
        """

    private static let freeTSAAnchor = """
        MIIH/zCCBeegAwIBAgIJAMHphhYNqOmAMA0GCSqGSIb3DQEBDQUAMIGVMREwDwYDVQQKEwhGcmVl
        IFRTQTEQMA4GA1UECxMHUm9vdCBDQTEYMBYGA1UEAxMPd3d3LmZyZWV0c2Eub3JnMSIwIAYJKoZI
        hvcNAQkBFhNidXNpbGV6YXNAZ21haWwuY29tMRIwEAYDVQQHEwlXdWVyemJ1cmcxDzANBgNVBAgT
        BkJheWVybjELMAkGA1UEBhMCREUwHhcNMTYwMzEzMDE1MjEzWhcNNDEwMzA3MDE1MjEzWjCBlTER
        MA8GA1UEChMIRnJlZSBUU0ExEDAOBgNVBAsTB1Jvb3QgQ0ExGDAWBgNVBAMTD3d3dy5mcmVldHNh
        Lm9yZzEiMCAGCSqGSIb3DQEJARYTYnVzaWxlemFzQGdtYWlsLmNvbTESMBAGA1UEBxMJV3Vlcnpi
        dXJnMQ8wDQYDVQQIEwZCYXllcm4xCzAJBgNVBAYTAkRFMIICIjANBgkqhkiG9w0BAQEFAAOCAg8A
        MIICCgKCAgEAtgKODjAy8REQ2WTNqUudAnjhlCrpE6qlmQfNppeTmVvZrH4zutn+NwTaHAGpjSGv
        4/WRpZ1wZ3BRZ5mPUBZyLgq0YrIfQ5Fx0s/MRZPzc1r3lKWrMR9sAQx4mN4z11xFEO529L0dFJjP
        F9MD8Gpd2feWzGyptlelb+PqT+++fOa2oY0+NaMM7l/xcNHPOaMz0/2olk0i22hbKeVhvokPCqhF
        hzsuhKsmq4Of/o+t6dI7sx5h0nPMm4gGSRhfq+z6BTRgCrqQG2FOLoVFgt6iIm/BnNffUr7VDYd3
        zZmIwFOj/H3DKHoGik/xK3E82YA2ZulVOFRW/zj4ApjPa5OFbpIkd0pmzxzdEcL479hSA9dFiyVm
        SxPtY5ze1P+BE9bMU1PScpRzw8MHFXxyKqW13Qv7LWw4sbk3SciB7GACbQiVGzgkvXG6y85HOuvW
        NvC5GLSiyP9GlPB0V68tbxz4JVTRdw/Xn/XTFNzRBM3cq8lBOAVt/PAX5+uFcv1S9wFE8YjaBfWC
        P1jdBil+c4e+0tdywT2oJmYBBF/kEt1wmGwMmHunNEuQNzh1FtJY54hbUfiWi38mASE7xMtMhfj/
        C4SvapiDN837gYaPfs8x3KZxbX7C3YAsFnJinlwAUss1fdKar8Q/YVs7H/nU4c4Ixxxz4f67fcVq
        M2ITKentbCMCAwEAAaOCAk4wggJKMAwGA1UdEwQFMAMBAf8wDgYDVR0PAQH/BAQDAgHGMB0GA1Ud
        DgQWBBT6VQ2MNGZRQ0z357OnbJWveuaklzCBygYDVR0jBIHCMIG/gBT6VQ2MNGZRQ0z357OnbJWv
        euakl6GBm6SBmDCBlTERMA8GA1UEChMIRnJlZSBUU0ExEDAOBgNVBAsTB1Jvb3QgQ0ExGDAWBgNV
        BAMTD3d3dy5mcmVldHNhLm9yZzEiMCAGCSqGSIb3DQEJARYTYnVzaWxlemFzQGdtYWlsLmNvbTES
        MBAGA1UEBxMJV3VlcnpidXJnMQ8wDQYDVQQIEwZCYXllcm4xCzAJBgNVBAYTAkRFggkAwemGFg2o
        6YAwMwYDVR0fBCwwKjAooCagJIYiaHR0cDovL3d3dy5mcmVldHNhLm9yZy9yb290X2NhLmNybDCB
        zwYDVR0gBIHHMIHEMIHBBgorBgEEAYHyJAEBMIGyMDMGCCsGAQUFBwIBFidodHRwOi8vd3d3LmZy
        ZWV0c2Eub3JnL2ZyZWV0c2FfY3BzLmh0bWwwMgYIKwYBBQUHAgEWJmh0dHA6Ly93d3cuZnJlZXRz
        YS5vcmcvZnJlZXRzYV9jcHMucGRmMEcGCCsGAQUFBwICMDsaOUZyZWVUU0EgdHJ1c3RlZCB0aW1l
        c3RhbXBpbmcgU29mdHdhcmUgYXMgYSBTZXJ2aWNlIChTYWFTKTA3BggrBgEFBQcBAQQrMCkwJwYI
        KwYBBQUHMAGGG2h0dHA6Ly93d3cuZnJlZXRzYS5vcmc6MjU2MDANBgkqhkiG9w0BAQ0FAAOCAgEA
        aK9+v5OFYu9M6ztYC+L69sw1omdyli89lZAfpWMMh9CRmJhM6KBqM/ipwoLtnxyxGsbCPhcQjuTv
        zm+ylN6VwTMmIlVyVSLKYZcdSjt/eCUN+41K7sD7GVmxZBAFILnBDmTGJmLkrU0KuuIpj8lI/E6Z
        6NnmuP2+RAQSHsfBQi6sssnXMo4HOW5gtPO7gDrUpVXID++1P4XndkoKn7Svw5n0zS9fv1hxBcYI
        HPPQUze2u30bAQt0n0iIyRLzaWuhtpAtd7ffwEbASgzB7E+NGF4tpV37e8KiA2xiGSRqT5ndu28f
        gpOY87gD3ArZDctZvvTCfHdAS5kEO3gnGGeZEVLDmfEsv8TGJa3AljVa5E40IQDsUXpQLi8G+UC4
        1DWZu8EVT4rnYaCw1VX7ShOR1PNCCvjb8S8tfdudd9zhU3gEB0rxdeTy1tVbNLXW99y90xcwr1ZI
        DUwM/xQ/noO8FRhm0LoPC73Ef+J4ZBdrvWwauF3zJe33d4ibxEcb8/pz5WzFkeixYM2nsHhqHsBK
        w7JPouKNXRnl5IAE1eFmqDyC7G/VT7OF669xM6hbUt5G21JE4cNK6NNucS+fzg1JPX0+3VhsYZjj
        7D5uljRvQXrJ8iHgr/M6j2oLHvTAI2MLdq2qjZFDOCXsxBxJpbmLGBx9ow6ZerlUxzws2AWv2pk=
        """
}
