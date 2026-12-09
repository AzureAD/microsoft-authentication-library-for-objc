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

/// Fail-closed storage placeholder used until the concrete Keychain implementation is included.
///
/// Performs no Keychain access and retains no state. Both operations throw rather than allowing workflows
/// to proceed without durable registrations and global activated/previous token history.
internal struct MSALNativeAuthMFAKeychain: MSALNativeAuthMFAStoring {
    /// Always throws `storageUnavailable`; no persisted state is read.
    func load() throws -> MSALNativeAuthMFAStoredState {
        throw MSALNativeAuthMFAError.Reason.storageUnavailable
    }

    /// Always throws `storageUnavailable`; the supplied snapshot is not persisted.
    /// - Parameter state: The snapshot that would be saved by the concrete storage implementation.
    func save(_ state: MSALNativeAuthMFAStoredState) throws {
        throw MSALNativeAuthMFAError.Reason.storageUnavailable
    }
}
