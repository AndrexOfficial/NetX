//
//  ErrorConverter.swift
//  NetX
//
//  Created by Mapelli, Andrea Maria on 20/09/22.
//

import Foundation

extension NetXError {

    /// Builds the most descriptive error possible out of a failed exchange.
    ///
    /// Resolution order:
    /// 1. a JSON payload following a known error envelope (`reason` / `message` / `error_description` / `detail`...)
    /// 2. the transport `error`, normalized through ``NetXError/map(_:)-swift.type.method``
    /// 3. the HTTP status code (`429` → ``NetworkFailureReason/rateLimited(retryAfter:statusCode:)``, anything else →
    ///    ``NetworkFailureReason/unacceptableStatusCode(statusCode:data:)``)
    public init(urlResponse: URLResponse?, data: Data?, error: (any Error)?) {
        let httpResponse = urlResponse as? HTTPURLResponse
        let statusCode = httpResponse?.statusCode

        if let data, !data.isEmpty {
            if let serviceError = try? JSONDecoder().decode(ServiceErrorResponse.self, from: data),
               let message = serviceError.bestMessage {
                self = .networkFailed(
                    reason: .serviceError(
                        title: serviceError.bestTitle ?? "alert_title".localized,
                        message: message,
                        statusCode: statusCode,
                        exceptionCode: serviceError.exceptionCode ?? serviceError.sfccErrors?.errorCode
                    )
                )
                return
            }

            if let dictionary = data.toJSON() as? [String: Any],
               let message = (dictionary["error_description"] as? String)
                ?? (dictionary["message"] as? String)
                ?? (dictionary["detail"] as? String)
                ?? (dictionary["error"] as? String) {
                let errorCode: Int
                if let statusCodeString = dictionary["status"] as? String, let parsed = Int(statusCodeString) {
                    errorCode = parsed
                } else if let statusCodeInt = dictionary["status"] as? Int {
                    errorCode = statusCodeInt
                } else {
                    errorCode = statusCode ?? 500
                }

                let title = (dictionary["error"] as? String).flatMap { $0 == message ? nil : $0 }
                    ?? (dictionary["title"] as? String)
                    ?? "alert_title".localized
                self = .networkFailed(reason: .serviceError(title: title,
                                                            message: message,
                                                            statusCode: errorCode,
                                                            exceptionCode: dictionary["exceptionCode"] as? String))
                return
            }
        }

        if let error {
            self = NetXError.map(error)
            return
        }

        if let statusCode {
            if statusCode == 429 {
                let retryAfter = RetryPolicy.parseRetryAfter(httpResponse?.value(forHTTPHeaderField: HTTPHeaderField.retryAfter.rawValue))
                self = .networkFailed(reason: .rateLimited(retryAfter: retryAfter, statusCode: statusCode))
            } else {
                self = .networkFailed(reason: .unacceptableStatusCode(statusCode: statusCode, data: data))
            }
            return
        }

        self = .networkFailed(reason: .genericNetworkFailure)
    }
}
