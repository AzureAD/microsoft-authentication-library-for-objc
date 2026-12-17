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

/// Synchronous persistence boundary for complete MFA state snapshots.
///
/// The manager owns workflow transitions and its in-memory cache; implementations own serialization and
/// protection of credentials and personal data at rest. Storage failures must be surfaced to the caller,
/// not hidden as an empty state or a successful write.
internal protocol MSALNativeAuthMFAStoring: Sendable {
    /// Loads persisted registrations and global token history.
    /// - Returns: The complete stored-state snapshot.
    /// - Throws: A storage access or decoding failure, including unavailable storage.
    func load() throws -> MSALNativeAuthMFAStoredState

    /// Persists a complete snapshot. The manager decides whether an operation retains memory after a failed write.
    /// - Parameter state: Registrations and global token history to persist together, not a partial update.
    /// - Throws: A storage access or encoding failure, including unavailable storage.
    func save(_ state: MSALNativeAuthMFAStoredState) throws
}
