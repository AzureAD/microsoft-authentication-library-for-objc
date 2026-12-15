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


#import <XCTest/XCTest.h>
#import "MSALAuthenticationSchemePop+Internal.h"
#import "MSALAuthenticationSchemeBearer+Internal.h"
#import "MSALAuthenticationSchemeProtocol.h"
#import "MSALAuthenticationSchemeProtocolInternal.h"
#import "MSALDefinitions.h"
#import "MSIDAccessToken.h"
#import "MSIDDevicePopManager.h"
#import "MSIDAccountIdentifier.h"
#import "MSIDAccessTokenWithAuthScheme.h"
#import "MSIDAuthenticationScheme.h"
#import "MSIDAuthenticationSchemePop.h"
#import "MSIDOAuth2Constants.h"
#import "MSIDDevicePopManager.h"
#import "MSIDCacheConfig.h"
#import "MSIDAssymetricKeyKeychainGenerator.h"
#import "MSIDAssymetricKeyLookupAttributes.h"
#import "MSIDAssymetricKeyPair.h"
#import "NSData+MSIDExtensions.h"
#if !TARGET_OS_IPHONE
#import "MSIDAssymetricKeyLoginKeychainGenerator.h"
#endif
#import "MSIDConstants.h"
#import "MSIDKeychainTokenCache.h"
#import "MSIDMacKeychainTokenCache.h"
#import "MSALDevicePopManagerUtil.h"
#import "MSALExternalKeyPair.h"
#import "MSALExternalKeyPair+Internal.h"
#import "NSString+MSIDExtensions.h"
#import "MSALAuthenticationSchemeDPoP+Internal.h"
#import "MSIDAuthenticationSchemeDPoP.h"
#import "MSALError.h"

@interface MSALDPoPUnexpectedPopManager : MSIDDevicePopManager
@end

@implementation MSALDPoPUnexpectedPopManager

- (MSIDAssymetricKeyPair *)keyPair
{
    XCTFail(@"Caller-key DPoP must not read or generate a device key.");
    return nil;
}

- (NSString *)createSignedAccessToken:(__unused NSString *)accessToken
                           httpMethod:(__unused NSString *)httpMethod
                           requestUrl:(__unused NSString *)requestUrl
                                nonce:(__unused NSString *)nonce
                                error:(__unused NSError **)error
{
    XCTFail(@"Caller-key DPoP must not sign the access token.");
    return nil;
}

@end

@interface MSALAuthSchemeTests : XCTestCase

@end

@implementation MSALAuthSchemeTests

- (void)setUp
{
    [super setUp];
    self.continueAfterFailure = NO;
}

- (void)testBearerInit_shouldReturnAuthBearer_AndAllBearerAttributes
{
    MSALAuthenticationSchemeBearer *authScheme = [MSALAuthenticationSchemeBearer new];
    XCTAssertEqual(authScheme.scheme, MSALAuthSchemeBearer);
    XCTAssertTrue([authScheme.authenticationScheme isEqualToString:@"Bearer"]);
    
    MSIDAccessToken *msidAccessToken = [self populateBearerMSIDAccessToken];
    NSString *bearerAccessToken = [authScheme getClientAccessToken:msidAccessToken popManager:nil error:nil];
    XCTAssertEqual(bearerAccessToken, msidAccessToken.accessToken);
    
    NSString *expectAuthorHeader = @"Bearer token";
    XCTAssertTrue([[authScheme getAuthorizationHeader:bearerAccessToken] isEqualToString:expectAuthorHeader]);
    
    MSIDDevicePopManager *deviceManager = [MSIDDevicePopManager new];
    XCTAssertEqual([[authScheme getSchemeParameters:deviceManager] count], 0);
}

- (void)testInitWithPopParam_shouldReturnAuthPop
{
    
    MSALAuthenticationSchemePop *authScheme = [self generateAuthSchemePopInstance];
    XCTAssertEqual(authScheme.scheme, MSALAuthSchemePop);
    XCTAssertTrue([authScheme.authenticationScheme isEqualToString:@"Pop"]);
    
    MSIDAccessTokenWithAuthScheme *msidAccessToken = [self populatePopMSIDAccessToken];
    
    NSString *expectAuthorHeader = @"Pop token\0";
    XCTAssertFalse([[authScheme getAuthorizationHeader:msidAccessToken.accessToken] isEqualToString:expectAuthorHeader]);
}

- (void)test_CreateMSIDAuthSchemeWithCorrectParams_fromBearer_shouldReturnBearerScheme
{
    MSALAuthenticationSchemeBearer *authScheme = [MSALAuthenticationSchemeBearer new];

    MSIDAuthenticationScheme *msidAuthScheme = [authScheme createMSIDAuthenticationSchemeWithParams:[NSDictionary new]];
    XCTAssertTrue([msidAuthScheme isMemberOfClass:MSIDAuthenticationScheme.class]);
}

- (void)test_CreateMSIDAuthSchemeWithCorrectParams_fromPop_shouldReturnPopScheme
{
    MSALAuthenticationSchemePop *authScheme = [self generateAuthSchemePopInstance];
    MSIDAuthenticationScheme *msidAuthScheme = [authScheme createMSIDAuthenticationSchemeWithParams:[self preparePopSchemeParameter]];
    
    XCTAssertNotNil(msidAuthScheme);
    XCTAssertTrue([msidAuthScheme isMemberOfClass:MSIDAuthenticationSchemePop.class]);
}

- (void)test_CreateMSIDAuthSchemeWithIncorrectParams_fromPop_shouldReturnNil
{
    MSALAuthenticationSchemePop *authScheme = [self generateAuthSchemePopInstance];
    
    NSMutableDictionary *params = [NSMutableDictionary new];
    [params setObject:@"Pop1" forKey:MSID_OAUTH2_TOKEN_TYPE];
    [params setObject:@"eyJraWQiOiJYaU1hYWdoSXdCWXQwLWU2RUFydWxuaWtLbExVdVlrcXVHRk05YmE5RDF3In0" forKey:MSID_OAUTH2_REQUEST_CONFIRMATION];
    
    MSIDAuthenticationScheme *msidAuthScheme = [authScheme createMSIDAuthenticationSchemeWithParams:params];
    XCTAssertNil(msidAuthScheme);
}

- (void)test_getAccessToken_fromPopAuthScheme_InvalidAuthInput_shouldReturnNilStringAndError
{
    MSALAuthenticationSchemePop *authScheme = [self generateAuthSchemePopInstance];
    [authScheme setValue:nil forKey:@"requestUrl"];
    MSIDDevicePopManager *devicePopManager = [MSALDevicePopManagerUtil test_initWithValidCacheConfig];
    MSIDAccessTokenWithAuthScheme *msidAccessToken = [self populatePopMSIDAccessToken];
    NSError *error;
    // get signed access token for client
    NSString *signedAccessToken = [authScheme getClientAccessToken:msidAccessToken popManager:devicePopManager error:&error];
    XCTAssertTrue([NSString msidIsStringNilOrBlank:signedAccessToken]);
    XCTAssertNotNil(error);
}

- (void)test_getAccessToken_fromPopAuthScheme_InvalidDeviceManager_shouldReturnNilStringAndError
{
    MSALAuthenticationSchemePop *authScheme = [self generateAuthSchemePopInstance];
    [authScheme setValue:nil forKey:@"requestUrl"];
    MSIDDevicePopManager *devicePopManager = nil;
    MSIDAccessTokenWithAuthScheme *msidAccessToken = [self populatePopMSIDAccessToken];
    NSError *error;
    // get signed access token for client
    NSString *signedAccessToken = [authScheme getClientAccessToken:msidAccessToken popManager:devicePopManager error:&error];
    XCTAssertTrue([NSString msidIsStringNilOrBlank:signedAccessToken]);
    XCTAssertNotNil(error);
}

- (void)test_getAccessToken_fromPopAuthScheme_InvalidAccessToken_shouldReturnNilStringAndError
{
    MSALAuthenticationSchemePop *authScheme = [self generateAuthSchemePopInstance];
    [authScheme setValue:nil forKey:@"requestUrl"];
    MSIDDevicePopManager *devicePopManager = nil;
    MSIDAccessTokenWithAuthScheme *msidAccessToken = nil;
    NSError *error;
    // get signed access token for client
    NSString *signedAccessToken = [authScheme getClientAccessToken:msidAccessToken popManager:devicePopManager error:&error];
    XCTAssertTrue([NSString msidIsStringNilOrBlank:signedAccessToken]);
    XCTAssertNotNil(error);
}

- (void)test_getAccessToken_fromBearerAuthScheme_ValidInput_shouldReturnAT
{
    MSALAuthenticationSchemeBearer *authScheme = [MSALAuthenticationSchemeBearer new];
    MSIDDevicePopManager *devicePopManager = [MSALDevicePopManagerUtil test_initWithValidCacheConfig];
    MSIDAccessToken *msidAccessToken = [self populateBearerMSIDAccessToken];
    NSError *error;
    // get signed access token for client
    NSString *signedAccessToken = [authScheme getClientAccessToken:msidAccessToken popManager:devicePopManager error:&error];
    XCTAssertFalse([NSString msidIsStringNilOrBlank:signedAccessToken]);
    XCTAssertTrue([signedAccessToken isEqualToString:msidAccessToken.accessToken]);
}

- (void)testExternalKeyPair_getSchemeParametersAndSignedToken_ShouldUseExternalKey
{
    SecKeyRef privateKey = [self createRSA2048PrivateKey];
    SecKeyRef publicKey = SecKeyCopyPublicKey(privateKey);
    XCTAssertNotEqual(publicKey, NULL);
    NSError *error = nil;
    MSALExternalKeyPair *externalKeyPair = [[MSALExternalKeyPair alloc] initWithPrivateKey:privateKey
                                                                                 publicKey:publicKey
                                                                                     error:&error];
    XCTAssertNotNil(externalKeyPair);
    XCTAssertNil(error);

    NSURL *requestUrl = [NSURL URLWithString:@"https://signedhttprequest.azurewebsites.net/api/validateSHR"];
    MSALAuthenticationSchemePop *authScheme = [[MSALAuthenticationSchemePop alloc] initWithHttpMethod:MSALHttpMethodPOST
                                                                                           requestUrl:requestUrl
                                                                                                nonce:@"external-key-nonce"
                                                                                 additionalParameters:nil
                                                                                      externalKeyPair:externalKeyPair];
    MSIDDevicePopManager *defaultManager = [MSALDevicePopManagerUtil test_initWithValidCacheConfig];
    NSDictionary *schemeParameters = [authScheme getSchemeParameters:defaultManager];
    NSString *requestConfirmation = schemeParameters[MSID_OAUTH2_REQUEST_CONFIRMATION];
    NSString *decodedConfirmation = [requestConfirmation msidBase64UrlDecode];
    XCTAssertTrue([decodedConfirmation containsString:externalKeyPair.keyId]);
    XCTAssertEqualObjects(schemeParameters[MSID_OAUTH2_EXTERNAL_KEY_POP], @"1");

    MSIDAccessTokenWithAuthScheme *accessToken = [self populatePopMSIDAccessToken];
    NSString *signedAccessToken = [authScheme getClientAccessToken:accessToken popManager:defaultManager error:&error];
    XCTAssertNotNil(signedAccessToken);
    XCTAssertNil(error);

    NSArray<NSString *> *segments = [signedAccessToken componentsSeparatedByString:@"."];
    XCTAssertEqual(segments.count, 3);
    NSString *decodedHeader = [segments[0] msidBase64UrlDecode];
    NSData *headerData = [decodedHeader dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *header = [NSJSONSerialization JSONObjectWithData:headerData options:0 error:&error];
    XCTAssertNotNil(header);
    XCTAssertNil(error);
    XCTAssertEqualObjects(header[@"alg"], @"RS256");
    XCTAssertEqualObjects(header[@"typ"], @"pop");
    XCTAssertEqualObjects(header[@"kid"], externalKeyPair.keyId);

    NSData *signedData = [[NSString stringWithFormat:@"%@.%@", segments[0], segments[1]] dataUsingEncoding:NSUTF8StringEncoding];
    NSData *signature = [NSData msidDataFromBase64UrlEncodedString:segments[2]];
    CFErrorRef verificationError = NULL;
    BOOL signatureValid = SecKeyVerifySignature(publicKey,
                                                kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256,
                                                (__bridge CFDataRef)signedData,
                                                (__bridge CFDataRef)signature,
                                                &verificationError);
    XCTAssertTrue(signatureValid);
    XCTAssertEqual(verificationError, NULL);
    if (verificationError)
    {
        CFRelease(verificationError);
    }

    CFRelease(publicKey);
    CFRelease(privateKey);
}

- (void)testDeviceKeyPair_getSchemeParameters_shouldNotSetExternalKeyMarker
{
    MSALAuthenticationSchemePop *authScheme = [self generateAuthSchemePopInstance];
    MSIDDevicePopManager *devicePopManager = [MSALDevicePopManagerUtil test_initWithValidCacheConfig];

    NSDictionary *schemeParameters = [authScheme getSchemeParameters:devicePopManager];

    XCTAssertNil(schemeParameters[MSID_OAUTH2_EXTERNAL_KEY_POP]);
    XCTAssertEqualObjects(schemeParameters[MSID_OAUTH2_REQUEST_CONFIRMATION], devicePopManager.keyPair.jsonWebKey);
}

- (void)testExternalKeyPair_whenInternalPairIsMissing_shouldFailInitialization
{
    SecKeyRef privateKey = [self createRSA2048PrivateKey];
    SecKeyRef publicKey = SecKeyCopyPublicKey(privateKey);
    XCTAssertNotEqual(publicKey, NULL);
    NSError *error = nil;
    MSALExternalKeyPair *externalKeyPair = [[MSALExternalKeyPair alloc] initWithPrivateKey:privateKey
                                                                                 publicKey:publicKey
                                                                                     error:&error];
    XCTAssertNotNil(externalKeyPair);
    [externalKeyPair setValue:nil forKey:@"msidKeyPair"];

    MSALAuthenticationSchemePop *authScheme = [[MSALAuthenticationSchemePop alloc] initWithHttpMethod:MSALHttpMethodPOST
                                                                                           requestUrl:[NSURL URLWithString:@"https://contoso.com/path"]
                                                                                                nonce:nil
                                                                                 additionalParameters:nil
                                                                                      externalKeyPair:externalKeyPair];

    XCTAssertNil(authScheme);
    CFRelease(publicKey);
    CFRelease(privateKey);
}

- (void)testDPoPInit_whenConfirmationHasNoncanonicalJSON_shouldPreserveEncodingAndCopy
{
    NSString *json = @"{\n  \"xms_ksl\": \"sw\", \"kid\": \"Key-X\", \"optional\": null\n}";
    NSString *encodedConfirmation = [NSString msidBase64UrlEncodedStringFromData:[json dataUsingEncoding:NSUTF8StringEncoding]];
    NSMutableString *confirmation = [encodedConfirmation mutableCopy];
    NSError *error = nil;
    MSALAuthenticationSchemeDPoP *scheme = [[MSALAuthenticationSchemeDPoP alloc] initWithRequestConfirmation:confirmation error:&error];
    [confirmation setString:@"changed-after-initialization"];

    XCTAssertNotNil(scheme);
    XCTAssertNil(error);
    XCTAssertEqual(scheme.scheme, MSALAuthSchemeDPoP);
    XCTAssertEqualObjects(scheme.authenticationScheme, MSID_OAUTH2_DPOP);
    XCTAssertEqualObjects(scheme.requestConfirmation, encodedConfirmation);
    NSDictionary *parameters = [scheme getSchemeParameters:nil];
    XCTAssertEqualObjects(parameters, (@{
        MSID_OAUTH2_TOKEN_TYPE: MSID_OAUTH2_DPOP,
        MSID_OAUTH2_REQUEST_CONFIRMATION: encodedConfirmation
    }));

    MSIDAuthenticationScheme *nativeScheme = [scheme createMSIDAuthenticationSchemeWithParams:parameters];
    XCTAssertTrue([nativeScheme isKindOfClass:MSIDAuthenticationSchemeDPoP.class]);
    XCTAssertEqualObjects(nativeScheme.accessToken.kid, @"Key-X");
    XCTAssertEqualObjects(nativeScheme.tokenEndpointParameters[MSID_OAUTH2_REQUEST_CONFIRMATION], encodedConfirmation);
    XCTAssertEqualObjects([[nativeScheme copy] jsonDictionary], nativeScheme.jsonDictionary);
}

- (void)testDPoPInit_whenConfirmationIsMalformedOrBlank_shouldReturnSanitizedParameterError
{
    NSMutableArray<NSString *> *confirmations = [@[@"", @" \t\n", @"not-a-confirmation"] mutableCopy];
    for (NSString *json in @[@"{}", @"[]", @"{\"kid\":null}", @"{\"kid\":1}", @"{\"kid\":\"\"}", @"{\"kid\":\" \\n \"}"])
    {
        [confirmations addObject:[NSString msidBase64UrlEncodedStringFromData:[json dataUsingEncoding:NSUTF8StringEncoding]]];
    }

    for (NSString *confirmation in confirmations)
    {
        NSError *error = nil;
        MSALAuthenticationSchemeDPoP *scheme = [[MSALAuthenticationSchemeDPoP alloc] initWithRequestConfirmation:confirmation error:&error];

        XCTAssertNil(scheme);
        XCTAssertEqualObjects(error.domain, MSALErrorDomain);
        XCTAssertEqual(error.code, MSALErrorInternal);
        XCTAssertEqualObjects(error.userInfo[MSALInternalErrorCodeKey], @(MSALInternalErrorInvalidParameter));
        XCTAssertEqualObjects(error.userInfo[MSALErrorDescriptionKey],
                              @"DPoP requestConfirmation must encode a JSON object with a nonblank string kid.");
        XCTAssertNil(error.userInfo[MSID_OAUTH2_REQUEST_CONFIRMATION]);
    }
}

- (void)testDPoPInit_whenConfirmationIsNil_shouldRejectWithoutRequiringErrorOutput
{
    NSString *confirmation = nil;
    XCTAssertNil([[MSALAuthenticationSchemeDPoP alloc] initWithRequestConfirmation:confirmation error:nil]);
}

- (void)testDPoP_whenPopManagerIsSupplied_shouldReturnRawTokenWithoutUsingKeysOrSigner
{
    MSALAuthenticationSchemeDPoP *scheme = [[MSALAuthenticationSchemeDPoP alloc] initWithRequestConfirmation:@"eyJraWQiOiJLZXktWCJ9" error:nil];
    MSALDPoPUnexpectedPopManager *popManager = [MSALDPoPUnexpectedPopManager new];
    MSIDAuthenticationScheme *nativeScheme = [scheme createMSIDAuthenticationSchemeWithParams:[scheme getSchemeParameters:popManager]];
    MSIDAccessToken *accessToken = nativeScheme.accessToken;
    accessToken.accessToken = @"opaque-bound-access-token";
    accessToken.tokenType = @"dpop";
    NSError *error = nil;

    NSString *clientAccessToken = [scheme getClientAccessToken:accessToken popManager:popManager error:&error];

    XCTAssertNil(error);
    XCTAssertEqualObjects(clientAccessToken, accessToken.accessToken);
    XCTAssertEqualObjects([scheme getAuthorizationHeader:clientAccessToken], @"DPoP opaque-bound-access-token");
}

- (void)testDPoP_whenTokenTypeOrExactKeyDiffers_shouldReject
{
    MSALAuthenticationSchemeDPoP *scheme = [[MSALAuthenticationSchemeDPoP alloc] initWithRequestConfirmation:@"eyJraWQiOiJLZXktWCJ9" error:nil];
    MSIDAuthenticationScheme *nativeScheme = [scheme createMSIDAuthenticationSchemeWithParams:[scheme getSchemeParameters:nil]];
    MSIDAccessToken *accessToken = nativeScheme.accessToken;
    accessToken.accessToken = @"opaque-bound-access-token";

    for (NSString *tokenType in @[@"", @"Bearer", @"Pop", @"DPoP-extra"])
    {
        accessToken.tokenType = tokenType;
        NSError *error = nil;
        XCTAssertNil([scheme getClientAccessToken:accessToken popManager:nil error:&error]);
        XCTAssertEqual(error.code, MSIDErrorServerInvalidResponse);
    }

    accessToken.tokenType = MSID_OAUTH2_DPOP;
    for (id key in @[@"", @"key-x", @"Key-Y", NSNull.null])
    {
        accessToken.kid = key == NSNull.null ? nil : key;
        NSError *error = nil;
        XCTAssertNil([scheme getClientAccessToken:accessToken popManager:nil error:&error]);
        XCTAssertEqual(error.code, MSIDErrorServerInvalidResponse);
    }
}

- (void)testDPoP_whenPreparingMissingOrBlankAccessToken_shouldRejectWithCorrelationId
{
    MSALAuthenticationSchemeDPoP *scheme = [[MSALAuthenticationSchemeDPoP alloc] initWithRequestConfirmation:@"eyJraWQiOiJLZXktWCJ9" error:nil];
    NSUUID *correlationId = [NSUUID UUID];
    for (id value in @[NSNull.null, @"", @" \t\n"])
    {
        MSIDAccessToken *accessToken = nil;
        if (value != NSNull.null)
        {
            accessToken = [MSIDAccessToken new];
            accessToken.accessToken = value;
        }
        NSString *clientAccessToken = @"must-be-cleared";
        NSError *error = nil;

        XCTAssertNil([scheme prepareForResultWithAccessToken:accessToken
                                                  popManager:nil
                                               correlationId:correlationId
                                           clientAccessToken:&clientAccessToken
                                                       error:&error]);

        XCTAssertNil(clientAccessToken);
        XCTAssertEqual(error.code, MSIDErrorServerInvalidResponse);
        XCTAssertEqualObjects(error.userInfo[MSIDCorrelationIdKey], correlationId.UUIDString);
        XCTAssertEqualObjects(error.userInfo[MSIDErrorDescriptionKey], @"DPoP result is missing an access token.");
    }
}

- (void)testDPoP_whenNativeParametersAreInvalid_shouldRejectConstruction
{
    MSALAuthenticationSchemeDPoP *scheme = [[MSALAuthenticationSchemeDPoP alloc] initWithRequestConfirmation:@"eyJraWQiOiJLZXktWCJ9" error:nil];
    NSDictionary *wrongTypeParameters = @{
        MSID_OAUTH2_TOKEN_TYPE: @"Bearer",
        MSID_OAUTH2_REQUEST_CONFIRMATION: scheme.requestConfirmation
    };
    XCTAssertNil([scheme createMSIDAuthenticationSchemeWithParams:wrongTypeParameters]);
    XCTAssertNil([scheme createMSIDAuthenticationSchemeWithParams:@{MSID_OAUTH2_TOKEN_TYPE: MSID_OAUTH2_DPOP}]);
}

- (MSALAuthenticationSchemePop *) generateAuthSchemePopInstance
{
    MSALAuthenticationSchemePop *authScheme;
    NSURL *requestUrl = [NSURL URLWithString:@"https://signedhttprequest.azurewebsites.net/api/validateSHR"];
    authScheme = [[MSALAuthenticationSchemePop alloc] initWithHttpMethod:MSALHttpMethodPOST requestUrl:requestUrl nonce:nil additionalParameters:nil];
    return authScheme;
}

- (NSDictionary *) preparePopSchemeParameter
{
    NSMutableDictionary *params = [NSMutableDictionary new];
    [params setObject:@"Pop" forKey:MSID_OAUTH2_TOKEN_TYPE];
    [params setObject:@"eyJraWQiOiJYaU1hYWdoSXdCWXQwLWU2RUFydWxuaWtLbExVdVlrcXVHRk05YmE5RDF3In0" forKey:MSID_OAUTH2_REQUEST_CONFIRMATION];
    return params;
}

- (MSIDAccessToken *)populateBearerMSIDAccessToken
{
    MSIDAccessToken *token = [MSIDAccessToken new];
    token.accountIdentifier = [[MSIDAccountIdentifier alloc] initWithDisplayableId:@"legacy_id" homeAccountId:@"uid.utid"];
    token.environment = @"contoso.com";
    token.realm = @"common";
    token.clientId = @"clientId";
    token.additionalServerInfo = @{@"spe_info" : @"value2"};
    token.expiresOn = [NSDate dateWithTimeIntervalSince1970:1500000000];
    token.cachedAt = [NSDate dateWithTimeIntervalSince1970:1500000000];
    token.accessToken = @"token";
    token.resource = @"target";
    token.enrollmentId = @"enrollmentId";
    
    return token;
}

- (MSIDAccessTokenWithAuthScheme *)populatePopMSIDAccessToken
{
    MSIDAccessTokenWithAuthScheme *token = [MSIDAccessTokenWithAuthScheme new];
    token.accountIdentifier = [[MSIDAccountIdentifier alloc] initWithDisplayableId:@"legacy_id" homeAccountId:@"uid.utid"];
    token.environment = @"contoso.com";
    token.realm = @"common";
    token.clientId = @"clientId";
    token.additionalServerInfo = @{@"spe_info" : @"value2"};
    token.expiresOn = [NSDate dateWithTimeIntervalSince1970:1500000000];
    token.cachedAt = [NSDate dateWithTimeIntervalSince1970:1500000000];
    token.accessToken = @"token";
    token.resource = @"target";
    token.enrollmentId = @"enrollmentId";
    return token;
}

- (SecKeyRef)createRSA2048PrivateKey
{
    NSDictionary *attributes = @{
        (id)kSecAttrKeyType : (id)kSecAttrKeyTypeRSA,
        (id)kSecAttrKeySizeInBits : @2048
    };
    CFErrorRef error = NULL;
    SecKeyRef privateKey = SecKeyCreateRandomKey((__bridge CFDictionaryRef)attributes, &error);
    XCTAssertNotEqual(privateKey, NULL);
    XCTAssertEqual(error, NULL);
    if (error)
    {
        CFRelease(error);
    }

    return privateKey;
}

@end
