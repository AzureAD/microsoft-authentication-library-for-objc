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

internal enum MSALNativeAuthMFADeviceToken {
    private static let maximumByteCount = 4096
    private static let sandboxPrefix = "sb-apns2-"
    private static let productionPrefix = "apns2-"
    private static let hexDigits = Set("0123456789abcdefABCDEF".utf8)
    private static let digitsPerByte = 2

    static func environment(of token: String) throws -> MSALNativeAuthMFAAPNsEnvironment {
        let sandbox = token.hasPrefix(sandboxPrefix)
        let prefix = sandbox ? sandboxPrefix : productionPrefix
        let bytes = token.dropFirst(prefix.count).utf8
        guard token.hasPrefix(prefix), !bytes.isEmpty, bytes.count <= maximumByteCount * digitsPerByte,
              bytes.count.isMultiple(of: digitsPerByte), bytes.allSatisfy(hexDigits.contains) else {
            throw MSALNativeAuthMFAError.Reason.invalidDeviceToken
        }
        return sandbox ? .sandbox : .production
    }

    static func encode(_ data: Data, environment: MSALNativeAuthMFAAPNsEnvironment) throws -> String {
        guard !data.isEmpty, data.count <= maximumByteCount else {
            throw MSALNativeAuthMFAError.Reason.invalidDeviceToken
        }
        let prefix = environment == .sandbox ? sandboxPrefix : productionPrefix
        return prefix + (data as NSData).msidHexString()
    }
}
