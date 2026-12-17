// ------------------------------------------------------------------------------
//
// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files(the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and / or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions :
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.
//
// ------------------------------------------------------------------------------

import Foundation
@_implementationOnly import MSAL_Private

internal final class MSALNativeAuthMFAHttpErrorHandler: NSObject, MSIDHttpRequestErrorHandling {
    // swiftlint:disable:next function_parameter_count
    func handleError(
        _ error: Error?,
        httpResponse: HTTPURLResponse?,
        data: Data?,
        httpRequest: MSIDHttpRequestProtocol?,
        responseSerializer: MSIDResponseSerialization?,
        externalSSOContext ssoContext: MSIDExternalSSOContext?,
        context: MSIDRequestContext?,
        completionBlock: MSIDHttpRequestDidCompleteBlock?
    ) {
        if let error {
            completionBlock?(nil, Self.transportFailure(for: error))
            return
        }

        guard let httpResponse, let responseSerializer else {
            completionBlock?(nil, MSALNativeAuthMFAError.Reason.transportFailure)
            return
        }

        do {
            // MSIDHttpRequest sends every non-200 status here, including Graph's successful 204/404.
            let result = try responseSerializer.responseObject(for: httpResponse, data: data, context: context)
            completionBlock?(result, nil)
        } catch {
            completionBlock?(nil, error)
        }
    }

    static func callbackError(_ error: Error) -> Error {
        if error is CancellationError || error is MSALNativeAuthMFAError.Reason {
            return error
        }
        return transportFailure(for: error)
    }

    private static func transportFailure(for error: Error) -> MSALNativeAuthMFAError.Reason {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else {
            return .transportFailure
        }

        switch error.code {
        case URLError.timedOut.rawValue:
            return .transportTimedOut
        case URLError.cannotFindHost.rawValue, URLError.cannotConnectToHost.rawValue,
             URLError.dnsLookupFailed.rawValue, URLError.networkConnectionLost.rawValue,
             URLError.notConnectedToInternet.rawValue:
            return .connectivityFailure
        default:
            return .transportFailure
        }
    }
}
