//
//  ErrorConverter.swift
//  CYCL-e Around
//
//  Created by Mapelli, Andrea Maria on 20/09/22.
//

import Foundation

extension ErrorHandler {

    init(urlResponse: URLResponse?, data: Data?, error: Error?) {
        if let errorData = data,
           let serviceError = try? JSONDecoder().decode(ServiceErrorResponse.self, from: errorData),
           let errorMessage = serviceError.reason,
            let statusCode = urlResponse?.getStatusCode() {
            let title = "app_failure_generic_error".localized
            self = .networkFailed(
                reason: .serviceError(
                    title: title,
                    message: errorMessage,
                    statusCode: statusCode,
                    exceptionCode: nil
                )
            )
        } else if let jsonDic = data?.toJSON() as? [String: Any],
                  let jsonData = try? JSONSerialization.data(withJSONObject: jsonDic, options: .prettyPrinted),
                  let decoded = try? JSONSerialization.jsonObject(with: jsonData, options: []),
                  let dic = decoded as? [String: Any] {
            let errorCode: Int
            
            if let statusCodeString = dic["status"] as? String,
               let statusCode = Int(statusCodeString) {
                errorCode = statusCode
            } else if let statusCode = urlResponse?.getStatusCode() {
                errorCode = statusCode
            } else {
                errorCode = 500
            }
            
            let title = (dic["error"] as? String) == nil ? (dic["error"] as? String) : (dic["error"] as? String)
            let errorTitle: String = title ?? "app_failure_generic_error".localized
            let message = (dic["error_description"] as? String) == nil ? (dic["message"] as? String) : (dic["error_description"] as? String)
            let errorMessage: String = message ?? "app_failure_generic_error".localized
            let exceptionCode = dic["exceptionCode"] as? String
            self = .networkFailed(reason: .serviceError(title: errorTitle,
                                                        message: errorMessage,
                                                        statusCode: errorCode,
                                                        exceptionCode: exceptionCode))
        } else if let error = error {
            if (error as NSError).code == -1009 /* NO INTERNET */ {
                self = .networkFailed(reason: .connectionAbsent)
            } else {
                self = .networkFailed(reason: .genericFailed(error: error, statusCode: (error as NSError).code))
            }
        } else {
            self = .networkFailed(reason: .genericNetworkFailure)
        }
    }
}
