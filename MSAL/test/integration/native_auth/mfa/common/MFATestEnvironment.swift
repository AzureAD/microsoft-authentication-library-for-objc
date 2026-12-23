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
// furnished to do so, subject to the following conditions:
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

import XCTest
import MSAL

// XCTest activities are synchronous. Await the operation before reporting its result and checking it.
@MainActor
func runMFAStep<Value, Output>(
    _ name: String,
    perform: @MainActor () async throws -> Value,
    verify: (Value) throws -> Output
) async throws -> Output {
    let result: Result<Value, Error>
    do {
        result = .success(try await perform())
    } catch {
        result = .failure(error)
    }

    return try XCTContext.runActivity(named: name) { _ in
        try verify(result.get())
    }
}

@MainActor
func runMFAStep<Value>(_ name: String, perform: @MainActor () async throws -> Value) async throws -> Value {
    try await runMFAStep(name, perform: perform, verify: { $0 })
}

@MainActor
func runMFAStep<Failure: Error>(
    _ name: String,
    expecting: Failure.Type,
    perform: @MainActor () async throws -> Void,
    verify: (Failure) throws -> Void
) async throws {
    try await runMFAStep(name) { () async throws -> Failure? in
        do {
            try await perform()
            return nil
        } catch let error as Failure {
            return error
        }
    } verify: { error in
        try verify(XCTUnwrap(error, "Expected \(expecting)"))
    }
}

protocol MFATestEnvironment: Sendable {
    var manager: MSALNativeAuthMFAManager { get }
}

struct MFATestPush: Sendable {
    let guid: String
    let registrationId: String
    let payload: [String: String]
}
