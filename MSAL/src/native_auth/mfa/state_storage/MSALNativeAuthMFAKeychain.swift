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
import Security

internal struct MSALNativeAuthMFAKeychain: MSALNativeAuthMFAStoring {
    internal struct Operations: Sendable {
        let copyMatching: @Sendable ([String: Any]) -> (status: OSStatus, value: Any?)
        let update: @Sendable ([String: Any], [String: Any]) -> OSStatus
        let add: @Sendable ([String: Any]) -> OSStatus

        static let live = Operations(
            copyMatching: { query in
                var value: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &value)
                return (status, value)
            },
            update: { query, attributes in
                SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            },
            add: { attributes in
                SecItemAdd(attributes as CFDictionary, nil)
            }
        )
    }

    private let operations: Operations
    private let service: String

    init(operations: Operations = .live, eeidClientId: UUID? = nil) {
        self.operations = operations
        service = eeidClientId.map { "com.microsoft.msal.mfa.eeid.v1." + $0.uuidString.lowercased() }
            ?? "com.microsoft.msal.mfa.v1"
    }

    private var query: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "registration-state",
            kSecAttrSynchronizable as String: false
        ]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }

    func load() throws -> MSALNativeAuthMFAStoredState {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let result = operations.copyMatching(query)
        if result.status == errSecItemNotFound { return MSALNativeAuthMFAStoredState() }
        guard result.status == errSecSuccess else {
            throw MSALNativeAuthMFAError.Reason.storageFailure(status: result.status)
        }
        guard let data = result.value as? Data else { throw MSALNativeAuthMFAError.Reason.invalidResponse }
        do {
            return try JSONDecoder().decode(MSALNativeAuthMFAStoredState.self, from: data)
        } catch {
            throw MSALNativeAuthMFAError.Reason.storageFailure(status: errSecDecode)
        }
    }

    func save(_ state: MSALNativeAuthMFAStoredState) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(state)
        } catch {
            throw MSALNativeAuthMFAError.Reason.storageFailure(status: errSecParam)
        }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = operations.update(query, attributes)
        if status == errSecItemNotFound {
            status = operations.add(query.merging(attributes) { _, new in new })
        }
        guard status == errSecSuccess else {
            throw MSALNativeAuthMFAError.Reason.storageFailure(status: status)
        }
    }
}
