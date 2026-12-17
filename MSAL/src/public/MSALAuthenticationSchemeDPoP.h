//------------------------------------------------------------------------------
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
//------------------------------------------------------------------------------

#import "MSALAuthenticationSchemeProtocol.h"

NS_ASSUME_NONNULL_BEGIN

/**
 Requests a DPoP access token bound to a caller-supplied public key confirmation.

 Set this object on `MSALTokenParameters.authenticationScheme` for browser-based
 interactive or silent acquisition. Reuse the same confirmation to retrieve cached
 tokens for the same key. Browser-based CIAM acquisition requires the
 `enable_dpop_acquisition_parity` feature flight, which is off by default.

 MSAL returns the raw bound token in `MSALResult.accessToken` and a
 `DPoP <access-token>` authorization header. The caller owns the key lifecycle
 and creates any proofs required by the resource. MSAL does not receive private
 keys or create DPoP proofs. Token-endpoint challenges requiring a caller proof
 are returned as terminal errors.
 */
@interface MSALAuthenticationSchemeDPoP : NSObject <MSALAuthenticationSchemeProtocol>

@property (nonatomic, readonly) MSALAuthScheme scheme;

/** The original, copied base64url-encoded `req_cnf` value. */
@property (nonatomic, readonly, copy) NSString *requestConfirmation;

/**
 Initializes a scheme with a public confirmation for a caller-owned key.

 @param requestConfirmation Base64url-encoded JSON object containing a nonblank
        string `kid`. The original encoding is preserved without reserialization.
 @param error On failure, an error in `MSALErrorDomain` with code
        `MSALErrorInternal` and `MSALInternalErrorInvalidParameter` under
        `MSALInternalErrorCodeKey`. The error does not include the confirmation.
 @return An immutable authentication scheme, or nil if the confirmation is invalid.
 */
- (nullable instancetype)initWithRequestConfirmation:(NSString *)requestConfirmation
                                              error:(NSError * _Nullable __autoreleasing * _Nullable)error NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
