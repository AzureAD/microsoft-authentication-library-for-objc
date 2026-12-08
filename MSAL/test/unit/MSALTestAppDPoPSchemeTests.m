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

#import <XCTest/XCTest.h>
#import "MSALTestAppDPoPScheme.h"
#import "MSALResult+Internal.h"
#import "MSALAADAuthority.h"
#import "MSIDAccessTokenWithAuthScheme.h"
#import "MSIDAssymetricKeyPair.h"
#import "MSIDAuthenticationSchemeDPoP.h"
#import "MSIDDevicePopManager.h"
#import "MSIDTokenResult.h"
#import "MSIDError.h"
#import "MSIDOAuth2Constants.h"
#import "NSData+MSIDExtensions.h"

@interface MSALTestAppDPoPScheme (BrokerOnlyTests)
- (instancetype)initWithRequestURL:(NSURL *)url
                        httpMethod:(NSString *)method
                           keyPair:(MSIDAssymetricKeyPair *)keyPair
         resourceValidationEnabled:(BOOL)resourceValidationEnabled
                             error:(NSError **)error;
@end

@interface MSALTestAppDPoPSchemeTests : XCTestCase
@property (nonatomic) MSIDAssymetricKeyPair *keyPair;
@property (nonatomic) MSIDDevicePopManager *popManager;
@property (nonatomic) MSALTestAppDPoPScheme *scheme;
@end

@implementation MSALTestAppDPoPSchemeTests

- (void)setUp
{
    [super setUp];
    self.continueAfterFailure = NO;
    NSDictionary *attributes = @{(__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeRSA,
                                 (__bridge id)kSecAttrKeySizeInBits: @2048};
    SecKeyRef privateKey = SecKeyCreateRandomKey((__bridge CFDictionaryRef)attributes, NULL);
    XCTAssertNotEqual(privateKey, NULL);
    SecKeyRef publicKey = SecKeyCopyPublicKey(privateKey);
    XCTAssertNotEqual(publicKey, NULL);
    self.keyPair = [[MSIDAssymetricKeyPair alloc] initWithPrivateKey:privateKey publicKey:publicKey privateKeyDict:@{}];
    CFRelease(privateKey);
    CFRelease(publicKey);
    self.popManager = [MSIDDevicePopManager new];
    NSError *error = nil;
    self.scheme = [[MSALTestAppDPoPScheme alloc] initWithRequestURL:[NSURL URLWithString:@"https://EXAMPLE.invalid:443/api?query=value#fragment"]
                                                       httpMethod:@"post" keyPair:self.keyPair error:&error];
    XCTAssertNotNil(self.scheme);
    XCTAssertNil(error);
}

- (MSIDAccessTokenWithAuthScheme *)accessToken
{
    MSIDAccessTokenWithAuthScheme *token = [MSIDAccessTokenWithAuthScheme new];
    token.tokenType = MSID_OAUTH2_DPOP;
    token.kid = self.keyPair.kid;
    token.accessToken = @"synthetic-dpop-test-value";
    return token;
}

- (NSDictionary *)decodePart:(NSUInteger)index proof:(NSString *)proof
{
    NSArray *parts = [proof componentsSeparatedByString:@"."];
    XCTAssertEqual(parts.count, 3U);
    NSData *data = [NSData msidDataFromBase64UrlEncodedString:parts[index]];
    NSError *error = nil;
    NSDictionary *decoded = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    XCTAssertNotNil(decoded);
    XCTAssertNil(error);
    return decoded;
}

- (BOOL)verifyProof:(NSString *)proof publicKey:(SecKeyRef)publicKey
{
    NSArray *parts = [proof componentsSeparatedByString:@"."];
    NSData *input = [[NSString stringWithFormat:@"%@.%@", parts[0], parts[1]] dataUsingEncoding:NSUTF8StringEncoding];
    NSData *signature = [NSData msidDataFromBase64UrlEncodedString:parts[2]];
    return SecKeyVerifySignature(publicKey, kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256,
                                 (__bridge CFDataRef)input, (__bridge CFDataRef)signature, NULL);
}

- (void)testGetClientAccessToken_whenBindingMatches_shouldKeepRawTokenAndSignSeparateHeaders
{
    NSDictionary *parameters = [self.scheme getSchemeParameters:self.popManager];
    MSIDAuthenticationScheme *typedScheme = [self.scheme createMSIDAuthenticationSchemeWithParams:parameters];
    XCTAssertTrue([typedScheme isKindOfClass:MSIDAuthenticationSchemeDPoP.class]);
    MSIDAccessTokenWithAuthScheme *token = [self accessToken];
    NSError *error = nil;
    XCTAssertEqualObjects([self.scheme getClientAccessToken:token popManager:self.popManager error:&error], token.accessToken);
    XCTAssertNil(error);
    NSDictionary *headers = self.scheme.authorizationHeaders;
    XCTAssertEqual(headers.count, 2U);
    XCTAssertEqualObjects(headers[@"Authorization"], [@"DPoP " stringByAppendingString:token.accessToken]);
    NSString *proof = headers[@"DPoP"];
    NSDictionary *header = [self decodePart:0 proof:proof];
    NSDictionary *payload = [self decodePart:1 proof:proof];
    XCTAssertEqualObjects(header[@"typ"], @"dpop+jwt");
    XCTAssertEqualObjects(header[@"alg"], @"RS256");
    XCTAssertEqualObjects(header[@"jwk"][@"n"], self.keyPair.keyModulus);
    XCTAssertNil(header[@"jwk"][@"d"]);
    XCTAssertEqualObjects(payload[@"htm"], @"POST");
    XCTAssertEqualObjects(payload[@"htu"], @"https://example.invalid/api");
    XCTAssertEqualObjects(payload[@"ath"], [[[token.accessToken dataUsingEncoding:NSUTF8StringEncoding] msidSHA256] msidBase64UrlEncodedString]);
    XCTAssertGreaterThan([payload[@"jti"] length], 0U);
    XCTAssertEqualWithAccuracy([payload[@"iat"] doubleValue], [NSDate date].timeIntervalSince1970, 10.0);
    XCTAssertTrue([self verifyProof:proof publicKey:self.keyPair.publicKeyRef]);
    NSURLRequest *request = [self.scheme resourceRequestWithError:&error];
    XCTAssertNotNil(request);
    XCTAssertEqualObjects(request.HTTPMethod, @"POST");
    XCTAssertEqualObjects(request.URL.query, @"query=value");
    XCTAssertEqualObjects([request valueForHTTPHeaderField:@"DPoP"], proof);
    XCTAssertEqualObjects(self.scheme.authorizationHeaders, headers);
}

- (void)testGetClientAccessToken_whenAcquiredAgain_shouldCreateFreshProofWithoutMutatingPriorHeaders
{
    NSError *error = nil;
    MSIDAccessTokenWithAuthScheme *token = [self accessToken];
    XCTAssertNotNil([self.scheme getClientAccessToken:token popManager:self.popManager error:&error]);
    NSDictionary *firstHeaders = self.scheme.authorizationHeaders;
    NSDictionary *firstPayload = [self decodePart:1 proof:firstHeaders[@"DPoP"]];
    XCTAssertNotNil([self.scheme getClientAccessToken:token popManager:self.popManager error:&error]);
    NSDictionary *secondHeaders = self.scheme.authorizationHeaders;
    NSDictionary *secondPayload = [self decodePart:1 proof:secondHeaders[@"DPoP"]];
    XCTAssertNotEqualObjects(firstHeaders[@"DPoP"], secondHeaders[@"DPoP"]);
    XCTAssertNotEqualObjects(firstPayload[@"jti"], secondPayload[@"jti"]);
    XCTAssertEqualObjects(firstHeaders[@"Authorization"], secondHeaders[@"Authorization"]);
    XCTAssertEqualObjects(self.scheme.authorizationHeaders, secondHeaders);
}

- (void)testGetClientAccessToken_whenTokenBindingIsWrong_shouldClearOldHeadersAndFail
{
    NSError *error = nil;
    MSIDAccessTokenWithAuthScheme *token = [self accessToken];
    XCTAssertNotNil([self.scheme getClientAccessToken:token popManager:self.popManager error:&error]);
    token.kid = @"different-test-binding";
    XCTAssertNil([self.scheme getClientAccessToken:token popManager:self.popManager error:&error]);
    XCTAssertEqual(error.code, MSIDErrorServerInvalidResponse);
    XCTAssertNil(self.scheme.authorizationHeaders);
    error = nil;
    XCTAssertNil([self.scheme resourceRequestWithError:&error]);
    XCTAssertNotNil(error);
}

- (void)testGetClientAccessToken_whenWrongSignerIsSelected_shouldLeaveRequestedBindingUnchanged
{
    NSDictionary *attributes = @{(__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeRSA,
                                 (__bridge id)kSecAttrKeySizeInBits: @2048};
    SecKeyRef privateKey = SecKeyCreateRandomKey((__bridge CFDictionaryRef)attributes, NULL);
    XCTAssertNotEqual(privateKey, NULL);
    SecKeyRef publicKey = SecKeyCopyPublicKey(privateKey);
    self.scheme.proofSigningKeyPair = [[MSIDAssymetricKeyPair alloc] initWithPrivateKey:privateKey publicKey:publicKey privateKeyDict:@{}];
    CFRelease(privateKey);
    CFRelease(publicKey);
    NSDictionary *parameters = [self.scheme getSchemeParameters:self.popManager];
    NSError *error = nil;
    XCTAssertNotNil([self.scheme getClientAccessToken:[self accessToken] popManager:self.popManager error:&error]);
    NSString *proof = self.scheme.authorizationHeaders[@"DPoP"];
    XCTAssertTrue([self verifyProof:proof publicKey:self.scheme.proofSigningKeyPair.publicKeyRef]);
    XCTAssertFalse([self verifyProof:proof publicKey:self.keyPair.publicKeyRef]);
    XCTAssertEqualObjects(parameters, [self.scheme getSchemeParameters:self.popManager]);
}

- (MSIDTokenResult *)tokenResult
{
    MSIDTokenResult *tokenResult = [MSIDTokenResult new];
    NSData *claims = [NSJSONSerialization dataWithJSONObject:@{@"tid": @"test-tenant"} options:0 error:nil];
    tokenResult.rawIdToken = [NSString stringWithFormat:@"eyJhbGciOiJub25lIn0.%@.", [claims msidBase64UrlEncodedString]];
    tokenResult.accessToken = [self accessToken];
    return tokenResult;
}

- (MSALTestAppDPoPScheme *)brokerOnlyScheme
{
    NSError *error = nil;
    MSALTestAppDPoPScheme *scheme = [[MSALTestAppDPoPScheme alloc] initWithRequestURL:nil
                                                                       httpMethod:@"GET"
                                                                          keyPair:self.keyPair
                                                        resourceValidationEnabled:NO
                                                                            error:&error];
    XCTAssertNotNil(scheme);
    XCTAssertNil(error);
    return scheme;
}

- (void)testSchemeWithProfile_whenBrokerOnly_shouldNotRequireAResourceURLAndPreserveModeOnCopy
{
    NSError *error = nil;
    MSALTestAppDPoPScheme *scheme = [MSALTestAppDPoPScheme schemeWithProfile:@{@"dpopValidateResource": @NO} error:&error];
    XCTAssertNotNil(scheme);
    XCTAssertNil(error);
    XCTAssertFalse(scheme.resourceValidationEnabled);
    MSALTestAppDPoPScheme *copy = [scheme copy];
    XCTAssertNotNil(copy);
    XCTAssertFalse(copy.resourceValidationEnabled);
}

- (void)testMSALResult_whenBrokerOnly_shouldKeepTheRawTokenWithoutPreparingResourceRequests
{
    MSIDTokenResult *tokenResult = [self tokenResult];
    MSALAADAuthority *authority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://login.microsoftonline.com/test-tenant"] error:nil];
    NSError *error = nil;
    MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult
                                                 authority:authority
                                                authScheme:[self brokerOnlyScheme]
                                                popManager:self.popManager
                                                     error:&error];
    XCTAssertNotNil(result);
    XCTAssertNil(error);
    XCTAssertEqualObjects(result.accessToken, tokenResult.accessToken.accessToken);
    MSALTestAppDPoPScheme *scheme = (MSALTestAppDPoPScheme *)result.authScheme;
    XCTAssertFalse(scheme.resourceValidationEnabled);
    XCTAssertNil(scheme.authorizationHeaders);
    XCTAssertNil([scheme resourceRequestWithError:&error]);
    XCTAssertEqual(error.code, MSIDErrorUnsupportedFunctionality);

    __block NSUInteger completionCount = 0;
    [scheme validateResourceWithCompletion:^(NSInteger status, NSError *resourceError)
    {
        completionCount++;
        XCTAssertEqual(status, 0);
        XCTAssertEqual(resourceError.code, MSIDErrorUnsupportedFunctionality);
    }];
    XCTAssertEqual(completionCount, 1U);
}

- (void)testMSALResult_whenRequestSchemeIsShared_shouldIsolateEachResultsProof
{
    MSIDTokenResult *tokenResult = [self tokenResult];
    MSALAADAuthority *authority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://login.microsoftonline.com/test-tenant"] error:nil];
    NSError *error = nil;
    MSALResult *first = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority authScheme:self.scheme popManager:self.popManager error:&error];
    XCTAssertNotNil(first);
    NSDictionary *firstHeaders = ((MSALTestAppDPoPScheme *)first.authScheme).authorizationHeaders;
    MSALResult *second = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority authScheme:self.scheme popManager:self.popManager error:&error];
    XCTAssertNotNil(second);
    XCTAssertNil(error);
    XCTAssertNotEqual(first.authScheme, second.authScheme);
    XCTAssertNotEqual(first.authScheme, self.scheme);
    XCTAssertNil(self.scheme.authorizationHeaders);
    XCTAssertNotEqualObjects(firstHeaders[@"DPoP"], ((MSALTestAppDPoPScheme *)second.authScheme).authorizationHeaders[@"DPoP"]);
    XCTAssertEqualObjects(((MSALTestAppDPoPScheme *)first.authScheme).authorizationHeaders, firstHeaders);
    XCTAssertEqualObjects(first.accessToken, tokenResult.accessToken.accessToken);
}

- (void)testMSALResult_whenTokenProjectionFails_shouldReturnErrorInsteadOfEmptySuccess
{
    MSALAADAuthority *authority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://login.microsoftonline.com/test-tenant"] error:nil];
    for (MSALTestAppDPoPScheme *scheme in @[self.scheme, [self brokerOnlyScheme]])
    {
        for (NSString *invalidField in @[@"key", @"type", @"access_token"])
        {
            MSIDTokenResult *tokenResult = [self tokenResult];
            if ([invalidField isEqualToString:@"key"])
            {
                tokenResult.accessToken.kid = @"different-test-binding";
            }
            else if ([invalidField isEqualToString:@"type"])
            {
                tokenResult.accessToken.tokenType = @"Bearer";
            }
            else
            {
                tokenResult.accessToken.accessToken = @"";
            }
            NSError *error = nil;
            MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority authScheme:scheme popManager:self.popManager error:&error];
            XCTAssertNil(result);
            XCTAssertEqual(error.code, MSIDErrorServerInvalidResponse);
        }
    }
}

- (void)testSchemeWithProfile_whenTargetIsMissingOrUnsafe_shouldRejectBeforeAcquisition
{
    for (NSDictionary *profile in @[@{}, @{@"dpopRequestUrl": @"http://example.invalid"},
                                    @{@"dpopRequestUrl": @"https://user@example.invalid"},
                                    @{@"dpopRequestUrl": @"https://example.invalid", @"dpopHttpMethod": @"INVALID"},
                                    @{@"dpopValidateResource": @"NO"}])
    {
        NSError *error = nil;
        XCTAssertNil([MSALTestAppDPoPScheme schemeWithProfile:profile error:&error]);
        XCTAssertEqual(error.code, MSIDErrorInvalidInternalParameter);
    }
}

@end
