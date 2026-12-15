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

#import "MSALTestCase.h"
#import "MSALResult+Internal.h"
#import "MSIDTokenResult.h"
#import "MSIDAccount.h"
#import "NSString+MSIDTestUtil.h"
#import "MSIDAccountIdentifier.h"
#import "MSIDAADV2IdTokenClaims.h"
#import "MSALTenantProfile.h"
#import "MSALAuthority.h"
#import "MSALAccount.h"
#import "MSALAccountId.h"
#import "MSALResult+Internal.h"
#import "MSALAADAuthority.h"
#import "MSALAuthority_Internal.h"
#import "MSIDAccessToken.h"
#import "MSALAuthenticationSchemeBearer+Internal.h"
#import "MSALAuthenticationSchemePop+Internal.h"
#import "MSALDevicePopManagerUtil.h"
#import "NSString+MSIDExtensions.h"
#import "MSIDAuthenticationSchemeDPoP.h"
#import "MSIDOAuth2Constants.h"
#import "MSALAuthenticationSchemeDPoP+Internal.h"
#import "MSALCIAMAuthority.h"
#import "MSALCIAMOauth2Provider.h"
#import "MSIDAuthority.h"
#import "MSALTestConstants.h"

@interface MSALResultPreparingBearerScheme : MSALAuthenticationSchemeBearer
@property (nonatomic) MSALResultPreparingBearerScheme *preparedScheme;
@property (nonatomic) NSError *preparationError;
@end

@implementation MSALResultPreparingBearerScheme

- (instancetype)prepareForResultWithAccessToken:(nullable MSIDAccessToken *)accessToken
                                     popManager:(nullable MSIDDevicePopManager *)popManager
                                  correlationId:(nullable __unused NSUUID *)correlationId
                              clientAccessToken:(NSString * _Nullable * _Nonnull)clientAccessToken
                                          error:(NSError * _Nullable * _Nullable)error
{
    if (self.preparationError)
    {
        if (error)
        {
            *error = self.preparationError;
        }
        return nil;
    }

    *clientAccessToken = accessToken ? [self getClientAccessToken:accessToken popManager:popManager error:error] : @"";
    self.preparedScheme = [self.class new];
    return self.preparedScheme;
}

@end

@interface MSALResultTests : MSALTestCase

@end

@implementation MSALResultTests

- (void)setUp
{
    [super setUp];
}

- (void)tearDown
{
    [super tearDown];
}

- (void)testMSALResultWithTokenResult_whenTokenResultIsNil_shouldReturnError_BearerFlow
{
    MSIDTokenResult *tokenResult = nil;
    
    NSError *error = nil;
    MSALAADAuthority *authority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://my.issuer.com/contoso.com"] error:nil];
    MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority authScheme:[MSALAuthenticationSchemeBearer new] popManager:nil error:&error];
    
    XCTAssertNil(result);
    XCTAssertEqualObjects(error.domain, @"MSIDErrorDomain");
    XCTAssertEqual(error.code, -51100);
    XCTAssertNotNil(error.userInfo);
    XCTAssertEqualObjects(error.userInfo[MSIDErrorDescriptionKey], @"Nil token result provided");
}

- (void)testMSALResultWithTokenResult_whenTokenResultIsNil_shouldReturnError_PopFlow
{
    MSIDTokenResult *tokenResult = nil;
    
    NSError *error = nil;
    MSALAADAuthority *authority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://my.issuer.com/contoso.com"] error:nil];
    MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority authScheme:[self generateAuthSchemePopInstance] popManager:[MSALDevicePopManagerUtil test_initWithValidCacheConfig] error:&error];
    
    XCTAssertNil(result);
    XCTAssertEqualObjects(error.domain, @"MSIDErrorDomain");
    XCTAssertEqual(error.code, -51100);
    XCTAssertNotNil(error.userInfo);
    XCTAssertEqualObjects(error.userInfo[MSIDErrorDescriptionKey], @"Nil token result provided");
}

- (void)testMSALResultWithTokenResult_whenTokenResultContainsInvalidIdToken_shouldReturnError_BearerFlow
{
    MSIDTokenResult *tokenResult = [MSIDTokenResult new];
    
    NSError *error = nil;
    MSALAADAuthority *authority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://my.issuer.com/contoso.com"] error:nil];
    MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority authScheme:[MSALAuthenticationSchemeBearer new] popManager:nil error:&error];
    
    XCTAssertNil(result);
    XCTAssertEqualObjects(error.domain, @"MSIDErrorDomain");
    XCTAssertEqual(error.code, -51401);
    XCTAssertNotNil(error.userInfo);
    XCTAssertEqualObjects(error.userInfo[MSIDErrorDescriptionKey], @"Nil id_token passed");
}

- (void)testMSALResultWithTokenResult_whenTokenResultContainsInvalidIdToken_shouldReturnError_Popflow
{
    MSIDTokenResult *tokenResult = [MSIDTokenResult new];
    
    NSError *error = nil;
    MSALAADAuthority *authority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://my.issuer.com/contoso.com"] error:nil];
    MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority authScheme:[self generateAuthSchemePopInstance] popManager:[MSALDevicePopManagerUtil test_initWithValidCacheConfig] error:&error];
    
    XCTAssertNil(result);
    XCTAssertEqualObjects(error.domain, @"MSIDErrorDomain");
    XCTAssertEqual(error.code, -51401);
    XCTAssertNotNil(error.userInfo);
    XCTAssertEqualObjects(error.userInfo[MSIDErrorDescriptionKey], @"Nil id_token passed");
}

- (void)testMSALResultWithTokenResult_whenTokenResultContainsNilAuthority_shouldReturnError_BearerFlow
{
    MSIDTokenResult *tokenResult = [MSIDTokenResult new];
    tokenResult.rawIdToken = @"eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJ0aWQiOiJ0ZW5hbnRfaWQifQ.t3T_3W7IcUfkjxTEUlM4beC1KccZJG7JaCJvTLjYg6M";
    
    NSError *error = nil;
    MSALAADAuthority *authority = nil;
    MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority authScheme:[MSALAuthenticationSchemeBearer new] popManager:nil error:&error];
    
    XCTAssertNil(result);
    XCTAssertEqualObjects(error.domain, @"MSIDErrorDomain");
    XCTAssertEqual(error.code, MSIDErrorInternal);
    XCTAssertNotNil(error.userInfo);
    XCTAssertEqualObjects(error.userInfo[MSIDErrorDescriptionKey], @"Nil authority in the result provided");
}

- (void)testMSALResultWithTokenResult_whenTokenResultContainsNilAuthority_shouldReturnError_PopFlow
{
    MSIDTokenResult *tokenResult = [MSIDTokenResult new];
    tokenResult.rawIdToken = @"eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJ0aWQiOiJ0ZW5hbnRfaWQifQ.t3T_3W7IcUfkjxTEUlM4beC1KccZJG7JaCJvTLjYg6M";
    
    NSError *error = nil;
    MSALAADAuthority *authority = nil;
    MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority authScheme:[self generateAuthSchemePopInstance] popManager:[MSALDevicePopManagerUtil test_initWithValidCacheConfig] error:&error];
    
    XCTAssertNil(result);
    XCTAssertEqualObjects(error.domain, @"MSIDErrorDomain");
    XCTAssertEqual(error.code, MSIDErrorInternal);
    XCTAssertNotNil(error.userInfo);
    XCTAssertEqualObjects(error.userInfo[MSIDErrorDescriptionKey], @"Nil authority in the result provided");
}

- (void)testMSALResultWithTokenResult_whenValidTokenResult_shouldReturnCorrectAttributes_BearerFlow
{
    MSALAADAuthority *msalAuthority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://login.microsoftonline.com/tenant_id"] error:nil];
    
    MSIDTokenResult *tokenResult = [MSIDTokenResult new];
    tokenResult.rawIdToken = @"eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJ0aWQiOiJ0ZW5hbnRfaWQifQ.t3T_3W7IcUfkjxTEUlM4beC1KccZJG7JaCJvTLjYg6M";
    NSError *claimsError = nil;
    MSIDAADV2IdTokenClaims *claims = [[MSIDAADV2IdTokenClaims alloc] initWithRawIdToken:tokenResult.rawIdToken error:&claimsError];
    __auto_type authority = [@"https://login.microsoftonline.com/tenant_id" aadAuthority];
    tokenResult.authority = msalAuthority.msidAuthority;
    MSIDAccount *account = [MSIDAccount new];
    account.environment = authority.environment;
    account.realm = authority.realm;
    account.localAccountId = @"local account id";
    account.accountIdentifier = [[MSIDAccountIdentifier alloc] initWithDisplayableId:@"legacy.id" homeAccountId:@"uid.tenant_id"];
    tokenResult.account = account;
    tokenResult.correlationId = [[NSUUID alloc] initWithUUIDString:@"00000000-0000-0000-0000-000000000001"];
    tokenResult.accessToken = [MSIDAccessToken new];
    tokenResult.accessToken.accessToken = @"access_token";
    
    NSError *error = nil;
    MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:msalAuthority authScheme:[MSALAuthenticationSchemeBearer new] popManager:nil error:&error];
    
    XCTAssertNotNil(result);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    XCTAssertEqualObjects(result.tenantProfile.tenantId, claims.realm);
    XCTAssertEqual(result.tenantProfile.identifier, @"local account id");
#pragma clang diagnostic pop
    XCTAssertNotNil(result.tenantProfile);
    XCTAssertEqualObjects(result.tenantProfile.environment, authority.environment);
    XCTAssertEqualObjects(result.tenantProfile.tenantId, authority.realm);
    XCTAssertEqual(result.tenantProfile.isHomeTenantProfile, YES);
    XCTAssertEqualObjects(result.tenantProfile.tenantId, @"tenant_id");
    XCTAssertNotNil(result.tenantProfile.claims);
    XCTAssertNotNil(result.account);
    XCTAssertEqualObjects(result.account.identifier, @"uid.tenant_id");
    XCTAssertNil(result.account.tenantProfiles);
    XCTAssertEqualObjects(tokenResult.correlationId.UUIDString, @"00000000-0000-0000-0000-000000000001");
    XCTAssertEqualObjects(result.accessToken, @"access_token");
    XCTAssertEqualObjects(result.authorizationHeader, @"Bearer access_token");
    
    MSIDAccessToken *emptyAccessToken = nil;
    tokenResult.accessToken = emptyAccessToken;
    error = nil;
    result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:msalAuthority authScheme:[MSALAuthenticationSchemeBearer new] popManager:nil error:&error];
    
    XCTAssertEqualObjects(result.accessToken, @"");
    XCTAssertEqualObjects(result.authorizationHeader, @"");
    XCTAssertNotNil(result);
    XCTAssertNil(error);
}

- (void)testMSALResultWithTokenResult_whenValidTokenResult_shouldReturnCorrectAttributes_PopFlow
{
    MSALAADAuthority *msalAuthority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://login.microsoftonline.com/tenant_id"] error:nil];
    
    MSIDTokenResult *tokenResult = [MSIDTokenResult new];
    tokenResult.rawIdToken = @"eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJ0aWQiOiJ0ZW5hbnRfaWQifQ.t3T_3W7IcUfkjxTEUlM4beC1KccZJG7JaCJvTLjYg6M";
    NSError *claimsError = nil;
    MSIDAADV2IdTokenClaims *claims = [[MSIDAADV2IdTokenClaims alloc] initWithRawIdToken:tokenResult.rawIdToken error:&claimsError];
    __auto_type authority = [@"https://login.microsoftonline.com/tenant_id" aadAuthority];
    tokenResult.authority = msalAuthority.msidAuthority;
    MSIDAccount *account = [MSIDAccount new];
    account.environment = authority.environment;
    account.realm = authority.realm;
    account.localAccountId = @"local account id";
    account.accountIdentifier = [[MSIDAccountIdentifier alloc] initWithDisplayableId:@"legacy.id" homeAccountId:@"uid.tenant_id"];
    tokenResult.account = account;
    tokenResult.correlationId = [[NSUUID alloc] initWithUUIDString:@"00000000-0000-0000-0000-000000000001"];
    tokenResult.accessToken = [MSIDAccessToken new];
    tokenResult.accessToken.accessToken = @"access_token";
    
    NSError *error = nil;
    MSIDDevicePopManager *popManager = [MSALDevicePopManagerUtil test_initWithValidCacheConfigWithEphemeralKeyGenerator];
    MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:msalAuthority authScheme:[self generateAuthSchemePopInstance] popManager:popManager error:&error];
    
    XCTAssertNotNil(result);
    XCTAssertNil(error);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    XCTAssertEqualObjects(result.tenantProfile.tenantId, claims.realm);
    XCTAssertEqual(result.tenantProfile.identifier, @"local account id");
#pragma clang diagnostic pop
    XCTAssertNotNil(result.tenantProfile);
    XCTAssertEqualObjects(result.tenantProfile.environment, authority.environment);
    XCTAssertEqualObjects(result.tenantProfile.tenantId, authority.realm);
    XCTAssertEqual(result.tenantProfile.isHomeTenantProfile, YES);
    XCTAssertEqualObjects(result.tenantProfile.tenantId, @"tenant_id");
    XCTAssertNotNil(result.tenantProfile.claims);
    XCTAssertNotNil(result.account);
    XCTAssertEqualObjects(result.account.identifier, @"uid.tenant_id");
    XCTAssertNil(result.account.tenantProfiles);
    XCTAssertNotNil(result.accessToken);
    XCTAssertTrue([result.authorizationHeader hasPrefix:@"Pop "]);
    NSArray<NSString *> *jwtParts = [result.accessToken componentsSeparatedByString:@"."];
    XCTAssertEqual(jwtParts.count, 3);
    NSDictionary *header = [[jwtParts.firstObject msidBase64UrlDecode] msidJson];
    XCTAssertEqualObjects(header[@"typ"], @"pop");
    XCTAssertEqualObjects(tokenResult.correlationId.UUIDString, @"00000000-0000-0000-0000-000000000001");
    
    MSIDAccessToken *emptyAccessToken = nil;
    tokenResult.accessToken = emptyAccessToken;
    error = nil;
    result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:msalAuthority authScheme:[self generateAuthSchemePopInstance] popManager:popManager error:&error];
    
    XCTAssertEqualObjects(result.accessToken, @"");
    XCTAssertEqualObjects(result.authorizationHeader, @"");
    XCTAssertNotNil(result);
    XCTAssertNil(error);
}

- (void)testMSALResultWithTokenResult_whenSchemePreparesIndependentState_shouldUsePreparedScheme
{
    MSALAADAuthority *authority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://login.microsoftonline.com/tenant_id"] error:nil];
    MSIDTokenResult *tokenResult = [MSIDTokenResult new];
    tokenResult.rawIdToken = @"eyJhbGciOiJub25lIn0.eyJ0aWQiOiJ0ZW5hbnRfaWQifQ.";
    tokenResult.accessToken = [MSIDAccessToken new];
    tokenResult.accessToken.accessToken = @"opaque-test-token";
    MSALResultPreparingBearerScheme *requestScheme = [MSALResultPreparingBearerScheme new];

    NSError *error = nil;
    MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority authScheme:requestScheme popManager:nil error:&error];

    XCTAssertNotNil(result);
    XCTAssertNil(error);
    XCTAssertEqual(result.authScheme, requestScheme.preparedScheme);
    XCTAssertNotEqual(result.authScheme, requestScheme);
    XCTAssertEqualObjects(result.authorizationHeader, @"Bearer opaque-test-token");
}

- (void)testMSALResultWithTokenResult_whenCallerKeyDPoPIsProjected_shouldReturnRawTokenWithoutSigner
{
    MSIDTokenResult *tokenResult = [self ciamDPoPTokenResult];
    MSALAuthenticationSchemeDPoP *requestScheme = [[MSALAuthenticationSchemeDPoP alloc] initWithRequestConfirmation:@"eyJraWQiOiJLZXktWCJ9" error:nil];
    MSALCIAMOauth2Provider *provider = [[MSALCIAMOauth2Provider alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                          tokenCache:nil
                                                                accountMetadataCache:nil];
    NSError *error = nil;

    MSALResult *result = [provider resultWithTokenResult:tokenResult
                                             authScheme:requestScheme
                                             popManager:nil
                                                  error:&error];

    XCTAssertNotNil(result);
    XCTAssertNil(error);
    XCTAssertEqual(result.authScheme, requestScheme);
    XCTAssertEqualObjects(result.accessToken, tokenResult.accessToken.accessToken);
    XCTAssertEqualObjects(result.authenticationScheme, MSID_OAUTH2_DPOP);
    XCTAssertEqualObjects(result.authorizationHeader, @"DPoP opaque-dpop-test-value");
    XCTAssertTrue([result.authority isKindOfClass:MSALCIAMAuthority.class]);
    XCTAssertEqualObjects(result.authority.url, tokenResult.authority.url);
}

- (void)testCIAMResult_whenDPoPTokenIsMissingOrHasWrongBinding_shouldRejectProjection
{
    MSALAuthenticationSchemeDPoP *requestScheme = [[MSALAuthenticationSchemeDPoP alloc] initWithRequestConfirmation:@"eyJraWQiOiJLZXktWCJ9" error:nil];
    MSALCIAMOauth2Provider *provider = [[MSALCIAMOauth2Provider alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                          tokenCache:nil
                                                                accountMetadataCache:nil];
    for (NSString *invalidField in @[@"missing-token", @"blank-token", @"missing-key", @"different-key", @"different-type"])
    {
        MSIDTokenResult *tokenResult = [self ciamDPoPTokenResult];
        if ([invalidField isEqualToString:@"missing-token"])
        {
            MSIDAccessToken *missingAccessToken = nil;
            tokenResult.accessToken = missingAccessToken;
        }
        else if ([invalidField isEqualToString:@"blank-token"])
        {
            tokenResult.accessToken.accessToken = @" \t\n";
        }
        else if ([invalidField isEqualToString:@"missing-key"])
        {
            tokenResult.accessToken.kid = nil;
        }
        else if ([invalidField isEqualToString:@"different-key"])
        {
            tokenResult.accessToken.kid = @"key-x";
        }
        else
        {
            tokenResult.accessToken.tokenType = @"Pop";
        }
        NSError *error = nil;

        MSALResult *result = [provider resultWithTokenResult:tokenResult
                                                 authScheme:requestScheme
                                                 popManager:nil
                                                      error:&error];

        XCTAssertNil(result, @"%@", invalidField);
        XCTAssertEqualObjects(error.domain, MSIDErrorDomain);
        XCTAssertEqual(error.code, MSIDErrorServerInvalidResponse);
        XCTAssertEqualObjects(error.userInfo[MSIDCorrelationIdKey], tokenResult.correlationId.UUIDString);
        XCTAssertFalse([error.userInfo.description containsString:@"opaque-dpop-test-value"]);
        XCTAssertFalse([error.userInfo.description containsString:requestScheme.requestConfirmation]);
    }
}

- (void)testMSALResultWithTokenResult_whenSchemeRejectsProjection_shouldReturnNilAndPreserveError
{
    MSALAADAuthority *authority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://login.microsoftonline.com/tenant_id"] error:nil];
    MSIDTokenResult *tokenResult = [MSIDTokenResult new];
    tokenResult.rawIdToken = @"eyJhbGciOiJub25lIn0.eyJ0aWQiOiJ0ZW5hbnRfaWQifQ.";
    tokenResult.accessToken = [MSIDAccessToken new];
    tokenResult.accessToken.accessToken = @"opaque-test-token";
    NSError *expectedError = [NSError errorWithDomain:MSIDErrorDomain
                                               code:MSIDErrorServerInvalidResponse
                                           userInfo:@{NSLocalizedDescriptionKey: @"Synthetic projection rejection."}];
    MSALResultPreparingBearerScheme *requestScheme = [MSALResultPreparingBearerScheme new];
    requestScheme.preparationError = expectedError;
    NSError *error = nil;

    MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult
                                                  authority:authority
                                                 authScheme:requestScheme
                                                 popManager:nil
                                                      error:&error];

    XCTAssertNil(result);
    XCTAssertEqual(error, expectedError);
    XCTAssertNil(requestScheme.preparedScheme);
}

- (void)testMSALResultWithTokenResult_whenPopSigningFails_shouldPreserveResultMetadataAndError
{
    MSALAADAuthority *authority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://login.microsoftonline.com/tenant_id"] error:nil];
    MSIDTokenResult *tokenResult = [MSIDTokenResult new];
    tokenResult.rawIdToken = @"eyJhbGciOiJub25lIn0.eyJ0aWQiOiJ0ZW5hbnRfaWQifQ.";
    tokenResult.accessToken = [MSIDAccessToken new];
    tokenResult.accessToken.accessToken = @"opaque-test-token";
    MSALAuthenticationSchemePop *scheme = [self generateAuthSchemePopInstance];

    NSError *error = nil;
    MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority authScheme:scheme popManager:nil error:&error];

    XCTAssertNotNil(result);
    XCTAssertEqualObjects(result.idToken, tokenResult.rawIdToken);
    XCTAssertNil(result.accessToken);
    XCTAssertEqualObjects(result.authorizationHeader, @"");
    XCTAssertEqualObjects(error.domain, MSIDErrorDomain);
    XCTAssertEqual(error.code, MSIDErrorInternal);
}

- (MSALAuthenticationSchemePop *) generateAuthSchemePopInstance
{
    MSALAuthenticationSchemePop *authScheme;
    NSURL *requestUrl = [NSURL URLWithString:@"https://signedhttprequest.azurewebsites.net/api/validateSHR"];
    authScheme = [[MSALAuthenticationSchemePop alloc] initWithHttpMethod:MSALHttpMethodPOST requestUrl:requestUrl nonce:nil additionalParameters:nil];
    return authScheme;
}

- (MSIDTokenResult *)ciamDPoPTokenResult
{
    MSALCIAMAuthority *authority = [[MSALCIAMAuthority alloc] initWithURL:[NSURL URLWithString:@"https://contoso.ciamlogin.com/tenant_id"] error:nil];
    MSIDAuthenticationSchemeDPoP *nativeScheme = [[MSIDAuthenticationSchemeDPoP alloc] initWithSchemeParameters:@{
        MSID_OAUTH2_TOKEN_TYPE: MSID_OAUTH2_DPOP,
        MSID_OAUTH2_REQUEST_CONFIRMATION: @"eyJraWQiOiJLZXktWCJ9"
    }];
    MSIDTokenResult *tokenResult = [MSIDTokenResult new];
    tokenResult.rawIdToken = @"eyJhbGciOiJub25lIn0.eyJ0aWQiOiJ0ZW5hbnRfaWQifQ.";
    tokenResult.authority = authority.msidAuthority;
    tokenResult.correlationId = [NSUUID UUID];
    tokenResult.accessToken = nativeScheme.accessToken;
    tokenResult.accessToken.accessToken = @"opaque-dpop-test-value";
    return tokenResult;
}

@end
