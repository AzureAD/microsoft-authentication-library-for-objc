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

internal enum MSALNativeAuthSASBase32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)
    private static let padding = UInt8(ascii: "=")
    private static let bitsPerSymbol = 5
    private static let symbolsPerBlock = 8

    static func decode(_ secret: String) throws -> Data {
        let input = secret.components(separatedBy: .whitespacesAndNewlines).joined()
        guard input.unicodeScalars.allSatisfy(\.isASCII) else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }

        var key = Data()
        var buffer: UInt32 = 0
        var bits = 0
        var paddingCount = 0
        for character in input.uppercased().utf8 {
            if character == padding {
                paddingCount += 1
                continue
            }
            guard paddingCount == 0, let index = alphabet.firstIndex(of: character) else {
                throw MSALNativeAuthMFAError.Reason.invalidResponse
            }

            buffer = (buffer << bitsPerSymbol) | UInt32(index)
            bits += bitsPerSymbol
            if bits >= UInt8.bitWidth {
                bits -= UInt8.bitWidth
                key.append(UInt8(buffer >> bits))
            }
            buffer &= (1 << bits) - 1
        }

        // RFC 4648 section 6: only partial-symbol zero bits may remain. Optional padding must finish exactly one block.
        guard !key.isEmpty, bits < bitsPerSymbol, buffer == 0,
              paddingCount < symbolsPerBlock,
              paddingCount == 0 || input.utf8.count.isMultiple(of: symbolsPerBlock) else {
            throw MSALNativeAuthMFAError.Reason.invalidResponse
        }
        return key
    }
}
