// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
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

#import "MSALAuthenticationSchemeProtocol.h"
#import "MSALAuthenticationSchemeProtocolInternal.h"

@class MSIDAssymetricKeyPair;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MSALTestAppDPoPResourceVerdict)
{
    MSALTestAppDPoPResourceInconclusive,
    MSALTestAppDPoPResourceAccepted,
    MSALTestAppDPoPResourceRejected,
    MSALTestAppDPoPResourceNotRun
};

// Only bounded, credential-free observations; these do not attest to issuer binding.
@interface MSALTestAppDPoPResourceResult : NSObject
@property (nonatomic, readonly, copy) NSString *caseName;
@property (nonatomic, readonly) MSALTestAppDPoPResourceVerdict verdict;
@property (nonatomic, readonly) NSInteger statusCode;
@property (nonatomic, readonly) NSUInteger attempts;
@property (nonatomic, readonly, copy) NSString *detail;
@end

// Test-app validation only; not a public MSAL proof-generation API.
@interface MSALTestAppDPoPScheme : NSObject <MSALAuthenticationSchemeProtocol, MSALAuthenticationSchemeProtocolInternal, NSCopying, NSURLSessionTaskDelegate>

@property (nonatomic, readonly) MSALAuthScheme scheme;
@property (nonatomic, readonly) NSString *authenticationScheme;
@property (nonatomic, readonly, nullable, copy) NSDictionary<NSString *, NSString *> *authorizationHeaders;
@property (nonatomic, readonly) BOOL resourceValidationEnabled;
@property (nonatomic, readonly) BOOL bindingValidationEnabled;

// Setting a different signer deliberately exercises resource-side wrong-key rejection.
@property (nonatomic, nullable) MSIDAssymetricKeyPair *proofSigningKeyPair;

// Set dpopValidateResource=NO for acquisition only; otherwise supply an HTTPS
// dpopRequestUrl and optionally dpopHttpMethod (GET). Opt in to the three-case
// enforcing-endpoint harness with dpopValidateBinding=YES in a separate profile.
+ (nullable instancetype)schemeWithProfile:(NSDictionary *)profile
                                    error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (nullable instancetype)initWithRequestURL:(nullable NSURL *)url
                                 httpMethod:(NSString *)method
                                    keyPair:(nullable MSIDAssymetricKeyPair *)keyPair
                                      error:(NSError * _Nullable __autoreleasing * _Nullable)error;

- (nullable NSURLRequest *)resourceRequestWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (void)validateResourceWithCompletion:(void (^)(NSInteger statusCode, NSError * _Nullable error))completion;
- (void)validateResourceBindingWithCompletion:(void (^)(NSArray<MSALTestAppDPoPResourceResult *> *results))completion;
+ (NSString *)bindingSummaryForResults:(NSArray<MSALTestAppDPoPResourceResult *> *)results;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
