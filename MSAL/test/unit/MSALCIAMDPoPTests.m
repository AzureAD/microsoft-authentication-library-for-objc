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
#import "MSALPublicClientApplication+Internal.h"
#import "MSALAuthenticationSchemeDPoP+Internal.h"
#import "MSALCIAMAuthority.h"
#import "MSALAuthority_Internal.h"
#import "MSALGlobalConfig.h"
#import "MSALInteractiveTokenParameters.h"
#import "MSALSilentTokenParameters.h"
#import "MSALWebviewParameters.h"
#import "MSALResult.h"
#import "MSALError.h"
#import "MSALAccount+Internal.h"
#import "MSALAccountId+Internal.h"
#import "MSALPublicClientApplicationConfig.h"
#import "MSALTestConstants.h"
#import "MSIDTestBundle.h"
#import "MSIDTestSwizzle.h"
#import "MSIDTestCacheDataSource.h"
#import "MSIDTestURLSession+MSAL.h"
#import "MSIDTestURLResponse+MSAL.h"
#import "MSIDTestURLResponse+Util.h"
#import "MSIDTestIdTokenUtil.h"
#import "MSIDTestIdentifiers.h"
#import "MSIDCIAMOauth2Factory.h"
#import "MSIDTokenResponse.h"
#import "MSIDAuthenticationScheme.h"
#import "MSIDAuthenticationSchemePop.h"
#import "MSIDAuthScheme.h"
#import "MSIDAccountIdentifier.h"
#import "MSIDAccessToken.h"
#import "MSIDConfiguration.h"
#import "MSIDDefaultTokenCacheAccessor.h"
#import "MSIDAuthority.h"
#import "MSIDFlightManager.h"
#import "MSIDRequestParameters.h"
#import "MSIDConstants.h"
#import "MSIDOAuth2Constants.h"
#import "MSIDLRUCache.h"
#import "MSIDWebviewAuthorization.h"
#import "MSIDWebAADAuthCodeResponse.h"
#import "MSIDAuthorizeWebRequestConfiguration.h"
#import "MSIDPkce.h"
#import "NSDictionary+MSIDExtensions.h"
#import "NSDictionary+MSIDTestUtil.h"
#import "NSOrderedSet+MSIDExtensions.h"
#import "XCTestCase+HelperMethods.h"

static NSString * const MSALCIAMDPoPAuthorityURL = @"https://contoso.ciamlogin.com/" DEFAULT_TEST_UTID;
static NSString * const MSALCIAMDPoPAuthorizationCode = @"ciam-test-code";
static NSString * const MSALCIAMDPoPRefreshToken = @"ciam-test-refresh-token";
static NSString * const MSALCIAMDPoPKeyId = @"Key-X";
static NSString * const MSALCIAMDPoPConfirmation = @"eyJraWQiOiJLZXktWCJ9";
static NSString * const MSALCIAMDPoPCallerProofErrorDescription = @"Synthetic unsupported caller-proof requirement.";
static char MSALCIAMDPoPCompletionQueueKey;

@interface MSALCIAMDPoPFlightProvider : NSObject <MSIDFlightManagerInterface>
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *flights;
@end

@implementation MSALCIAMDPoPFlightProvider

- (BOOL)boolForKey:(NSString *)flightKey
{
    return self.flights[flightKey].boolValue;
}

- (nullable NSString *)stringForKey:(__unused NSString *)key
{
    return nil;
}

@end

@interface MSALCIAMDPoPTests : MSALTestCase

@property (nonatomic) MSIDTestCacheDataSource *dataSource;
@property (nonatomic) MSALPublicClientApplication *application;
@property (nonatomic) MSALCIAMAuthority *authority;
@property (nonatomic) MSALAuthenticationSchemeDPoP *scheme;
@property (nonatomic) MSALCIAMDPoPFlightProvider *flightProvider;
@property (nonatomic, nullable) id<MSIDFlightManagerInterface> previousFlightProvider;
@property (nonatomic) MSALBrokeredAvailability previousBrokerAvailability;
@property (nonatomic) NSUInteger browserRequestCount;
@property (nonatomic, nullable) MSIDTestURLResponse *authorizationCodeResponse;
@property (nonatomic, nullable) dispatch_queue_t requestedCompletionQueue;

@end

@implementation MSALCIAMDPoPTests

- (void)setUp
{
    [super setUp];
    self.continueAfterFailure = NO;
    [MSIDTestBundle overrideBundleId:UNIT_TEST_DEFAULT_BUNDLE_ID];
    [MSIDTestBundle overrideObject:@[@{@"CFBundleURLSchemes": @[UNIT_TEST_DEFAULT_REDIRECT_SCHEME]}]
                           forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideObject:@[@"msauthv2", @"msauthv3"] forKey:@"LSApplicationQueriesSchemes"];
    self.previousBrokerAvailability = MSALGlobalConfig.brokerAvailability;
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityAuto;
    self.previousFlightProvider = MSIDFlightManager.sharedInstance.flightProvider;
    self.flightProvider = [MSALCIAMDPoPFlightProvider new];
    self.flightProvider.flights = @{MSID_FLIGHT_ENABLE_DPOP_ACQUISITION_PARITY: @YES};
    MSIDFlightManager.sharedInstance.flightProvider = self.flightProvider;
    self.authority = [[MSALCIAMAuthority alloc] initWithURL:[NSURL URLWithString:MSALCIAMDPoPAuthorityURL] error:nil];
    self.scheme = [[MSALAuthenticationSchemeDPoP alloc] initWithRequestConfirmation:MSALCIAMDPoPConfirmation error:nil];
    [self resetApplicationAndTransport];

    [MSIDTestSwizzle classMethod:@selector(startSessionWithWebView:oauth2Factory:configuration:context:completionHandler:)
                           class:MSIDWebviewAuthorization.class
                           block:(id)^(__unused id object,
                                       __unused NSObject<MSIDWebviewInteracting> *webview,
                                       MSIDOauth2Factory *factory,
                                       MSIDAuthorizeWebRequestConfiguration *configuration,
                                       id<MSIDRequestContext> context,
                                       MSIDWebviewAuthCompletionHandler completionHandler)
    {
        self.browserRequestCount += 1;
        if (!self.authorizationCodeResponse)
        {
            XCTFail(@"This acquisition must not open a browser.");
            completionHandler(nil, MSIDCreateError(MSIDErrorDomain, MSIDErrorInternal,
                                                    @"Unexpected browser request in a CIAM unit test.",
                                                    nil, nil, nil, context.correlationId, nil, NO));
            return;
        }

        XCTAssertTrue([factory isKindOfClass:MSIDCIAMOauth2Factory.class]);
        NSDictionary *query = [NSDictionary msidDictionaryFromWWWFormURLEncodedString:configuration.startURL.query];
        XCTAssertEqualObjects(query[MSID_OAUTH2_REQUEST_CONFIRMATION], self.scheme.requestConfirmation);
        XCTAssertEqualObjects(query[MSID_OAUTH2_CODE_CHALLENGE], configuration.pkce.codeChallenge);
        XCTAssertEqualObjects(query[MSID_OAUTH2_CODE_CHALLENGE_METHOD], @"S256");
        XCTAssertGreaterThan(configuration.pkce.codeVerifier.length, 0U);
        NSMutableDictionary *body = [self.authorizationCodeResponse->_requestParamsBody mutableCopy];
        body[MSID_OAUTH2_CODE_VERIFIER] = configuration.pkce.codeVerifier;
        [self.authorizationCodeResponse setUrlFormEncodedBody:body];

        NSString *redirect = [NSString stringWithFormat:@"%@?code=%@", UNIT_TEST_DEFAULT_REDIRECT_URI, MSALCIAMDPoPAuthorizationCode];
        MSIDWebAADAuthCodeResponse *response = [[MSIDWebAADAuthCodeResponse alloc] initWithURL:[NSURL URLWithString:redirect]
                                                                                     context:context
                                                                                       error:nil];
        completionHandler(response, nil);
    }];
}

- (void)tearDown
{
    [MSIDTestSwizzle reset];
    [MSIDTestURLSession clearResponses];
    [[MSIDLRUCache sharedInstance] removeAllObjects:nil];
    MSIDFlightManager.sharedInstance.flightProvider = self.previousFlightProvider;
    MSALGlobalConfig.brokerAvailability = self.previousBrokerAvailability;
    [super tearDown];
}

- (void)testCIAMInteractive_whenParityEnabled_shouldBindCodeAndReturnRawTokenFromReopenedCache
{
    self.requestedCompletionQueue = dispatch_queue_create("com.microsoft.msal.ciam-dpop.completion", DISPATCH_QUEUE_SERIAL);
    dispatch_queue_set_specific(self.requestedCompletionQueue,
                                &MSALCIAMDPoPCompletionQueueKey,
                                (__bridge void *)self.requestedCompletionQueue,
                                NULL);

    [self prepareAuthorizationCodeResponseWithJSON:[self tokenJSONWithAccessToken:@"interactive-dpop-token"
                                                                        tokenType:MSID_OAUTH2_DPOP
                                                                     confirmation:MSALCIAMDPoPKeyId]];
    [self enqueueResponses:@[[MSIDTestURLResponse oidcResponseForAuthority:MSALCIAMDPoPAuthorityURL],
                             self.authorizationCodeResponse]];
    NSError *error = nil;

    MSALResult *interactiveResult = [self acquireInteractiveWithError:&error];

    XCTAssertNotNil(interactiveResult);
    XCTAssertNil(error);
    XCTAssertEqualObjects(interactiveResult.accessToken, @"interactive-dpop-token");
    XCTAssertEqualObjects(interactiveResult.authorizationHeader, @"DPoP interactive-dpop-token");
    XCTAssertTrue([interactiveResult.authority isKindOfClass:MSALCIAMAuthority.class]);
    XCTAssertEqualObjects(interactiveResult.authority.url.absoluteString, MSALCIAMDPoPAuthorityURL);
    XCTAssertTrue([MSIDTestURLSession noResponsesLeft]);

    self.application = [self createApplication];
    MSALResult *cachedResult = [self acquireSilentForAccount:interactiveResult.account forceRefresh:NO error:&error];

    XCTAssertNotNil(cachedResult);
    XCTAssertNil(error);
    XCTAssertEqualObjects(cachedResult.accessToken, interactiveResult.accessToken);
    XCTAssertEqualObjects(cachedResult.authorizationHeader, interactiveResult.authorizationHeader);
    XCTAssertEqual(self.browserRequestCount, 1U);
    XCTAssertTrue([MSIDTestURLSession noResponsesLeft]);
    XCTAssertNil([self.application valueForKey:@"popManager"]);
}

- (void)testCIAMInteractive_whenCodeResponseHasWrongKey_shouldRejectWithoutRetry
{
    [self prepareAuthorizationCodeResponseWithJSON:[self tokenJSONWithAccessToken:@"must-not-be-returned"
                                                                        tokenType:MSID_OAUTH2_DPOP
                                                                     confirmation:@"key-x"]];
    [self enqueueResponses:@[[MSIDTestURLResponse oidcResponseForAuthority:MSALCIAMDPoPAuthorityURL],
                             self.authorizationCodeResponse]];
    NSError *error = nil;

    MSALResult *result = [self acquireInteractiveWithError:&error];

    XCTAssertNil(result);
    XCTAssertEqualObjects(error.domain, MSALErrorDomain);
    XCTAssertEqual(error.code, MSALErrorInternal);
    XCTAssertEqualObjects(error.userInfo[MSALErrorDescriptionKey], @"DPoP response type or key association is invalid.");
    XCTAssertNil([self cachedTokenForScheme:self.nativeScheme]);
    XCTAssertTrue([MSIDTestURLSession noResponsesLeft]);
    XCTAssertEqual(self.browserRequestCount, 1U);
}

- (void)testCIAMSilent_whenOnlyBearerTokenIsCached_shouldUseRefreshTokenForDPoPWithoutReplacingBearer
{
    MSIDAuthenticationScheme *bearerScheme = [MSIDAuthenticationScheme new];
    [self seedTokenForScheme:bearerScheme accessToken:@"cached-bearer-token"];
    MSIDTestURLResponse *response = [self refreshResponseWithJSON:[self tokenJSONWithAccessToken:@"refreshed-dpop-token"
                                                                                    tokenType:MSID_OAUTH2_DPOP
                                                                                 confirmation:MSALCIAMDPoPKeyId]];
    [self enqueueResponses:@[[MSIDTestURLResponse oidcResponseForAuthority:MSALCIAMDPoPAuthorityURL], response]];
    NSError *error = nil;

    MSALResult *result = [self acquireSilentForAccount:self.account forceRefresh:NO error:&error];

    XCTAssertNotNil(result);
    XCTAssertNil(error);
    XCTAssertEqualObjects(result.accessToken, @"refreshed-dpop-token");
    XCTAssertEqualObjects(result.authorizationHeader, @"DPoP refreshed-dpop-token");
    XCTAssertEqualObjects([self cachedTokenForScheme:bearerScheme].accessToken, @"cached-bearer-token");
    XCTAssertEqualObjects([self cachedTokenForScheme:self.nativeScheme].kid, MSALCIAMDPoPKeyId);
    XCTAssertEqual(self.browserRequestCount, 0U);
    XCTAssertTrue([MSIDTestURLSession noResponsesLeft]);
    XCTAssertNil([self.application valueForKey:@"popManager"]);
}

- (void)testCIAMSilent_whenCallerKeyChangesCase_shouldRefreshAndPreserveNeighboringCacheEntries
{
    MSIDAuthenticationScheme *firstScheme = self.nativeScheme;
    MSIDAuthenticationScheme *bearerScheme = [MSIDAuthenticationScheme new];
    MSIDAuthenticationSchemePop *popScheme = [[MSIDAuthenticationSchemePop alloc] initWithSchemeParameters:@{
        MSID_OAUTH2_TOKEN_TYPE: MSID_OAUTH2_POP,
        MSID_OAUTH2_REQUEST_CONFIRMATION: MSALCIAMDPoPConfirmation
    }];
    [self seedTokenForScheme:firstScheme accessToken:@"first-dpop-token"];
    [self seedTokenForScheme:bearerScheme accessToken:@"neighboring-bearer-token"];
    [self seedTokenForScheme:popScheme accessToken:@"neighboring-pop-token"];
    self.scheme = [[MSALAuthenticationSchemeDPoP alloc] initWithRequestConfirmation:[@{@"kid": @"key-x"} msidBase64UrlJson] error:nil];
    MSIDTestURLResponse *response = [self refreshResponseWithJSON:[self tokenJSONWithAccessToken:@"second-dpop-token"
                                                                                    tokenType:MSID_OAUTH2_DPOP
                                                                                 confirmation:@"key-x"]];
    [self enqueueResponses:@[[MSIDTestURLResponse oidcResponseForAuthority:MSALCIAMDPoPAuthorityURL], response]];
    NSError *error = nil;

    MSALResult *result = [self acquireSilentForAccount:self.account forceRefresh:NO error:&error];

    XCTAssertNotNil(result);
    XCTAssertNil(error);
    XCTAssertEqualObjects(result.accessToken, @"second-dpop-token");
    XCTAssertEqualObjects([self cachedTokenForScheme:self.nativeScheme].kid, @"key-x");
    XCTAssertEqualObjects([self cachedTokenForScheme:firstScheme].accessToken, @"first-dpop-token");
    XCTAssertEqualObjects([self cachedTokenForScheme:bearerScheme].accessToken, @"neighboring-bearer-token");
    XCTAssertEqualObjects([self cachedTokenForScheme:popScheme].accessToken, @"neighboring-pop-token");
    XCTAssertTrue([MSIDTestURLSession noResponsesLeft]);
    XCTAssertEqual(self.browserRequestCount, 0U);
}

- (void)testCIAMSilent_whenConfirmationEchoIsAbsent_shouldPreserveRequestedKeyAssociation
{
    [self seedTokenForScheme:[MSIDAuthenticationScheme new] accessToken:@"cached-bearer-token"];
    MSIDTestURLResponse *response = [self refreshResponseWithJSON:[self tokenJSONWithAccessToken:@"non-echoed-dpop-token"
                                                                                    tokenType:@"dpop"
                                                                                 confirmation:nil]];
    [self enqueueResponses:@[[MSIDTestURLResponse oidcResponseForAuthority:MSALCIAMDPoPAuthorityURL], response]];
    NSError *error = nil;

    MSALResult *result = [self acquireSilentForAccount:self.account forceRefresh:YES error:&error];

    XCTAssertNotNil(result);
    XCTAssertNil(error);
    XCTAssertEqualObjects(result.accessToken, @"non-echoed-dpop-token");
    XCTAssertEqualObjects([self cachedTokenForScheme:self.nativeScheme].kid, MSALCIAMDPoPKeyId);
    XCTAssertFalse([MSIDFlightManager.sharedInstance boolForKey:MSID_FLIGHT_BROWSER_CORE_DISABLE_REQ_CNF_VALIDATION]);
    XCTAssertTrue([MSIDTestURLSession noResponsesLeft]);
}

- (void)testCIAMSilent_whenAnotherTenantHasDPoPToken_shouldRefreshForRequestedTenant
{
    [self seedTokenForScheme:[MSIDAuthenticationScheme new] accessToken:@"cached-bearer-token"];
    MSIDAccessToken *otherTenantToken = self.nativeScheme.accessToken;
    otherTenantToken.environment = self.authority.msidAuthority.environment;
    otherTenantToken.realm = @"other-tenant";
    otherTenantToken.clientId = UNIT_TEST_CLIENT_ID;
    otherTenantToken.accountIdentifier = [[MSIDAccountIdentifier alloc] initWithDisplayableId:nil homeAccountId:DEFAULT_TEST_HOME_ACCOUNT_ID];
    otherTenantToken.scopes = self.allScopes;
    otherTenantToken.accessToken = @"other-tenant-dpop-token";
    otherTenantToken.expiresOn = [NSDate dateWithTimeIntervalSinceNow:3600];
    XCTAssertTrue([self.application.tokenCache saveToken:otherTenantToken context:nil error:nil]);
    MSIDTestURLResponse *response = [self refreshResponseWithJSON:[self tokenJSONWithAccessToken:@"requested-tenant-dpop-token"
                                                                                    tokenType:MSID_OAUTH2_DPOP
                                                                                 confirmation:MSALCIAMDPoPKeyId]];
    [self enqueueResponses:@[[MSIDTestURLResponse oidcResponseForAuthority:MSALCIAMDPoPAuthorityURL], response]];
    NSError *error = nil;

    MSALResult *result = [self acquireSilentForAccount:self.account forceRefresh:NO error:&error];

    XCTAssertNotNil(result);
    XCTAssertNil(error);
    XCTAssertEqualObjects(result.accessToken, @"requested-tenant-dpop-token");
    XCTAssertEqualObjects(result.authority.url.absoluteString, MSALCIAMDPoPAuthorityURL);
    XCTAssertEqualObjects([self cachedTokenForScheme:self.nativeScheme].realm, DEFAULT_TEST_UTID);
    XCTAssertTrue([MSIDTestURLSession noResponsesLeft]);
}

- (void)testCIAMSilent_whenResponseTypeOrBindingIsWrong_shouldRejectInBothLegacyValidationFlightStates
{
    for (NSNumber *disableLegacyValidation in @[@NO, @YES])
    {
        self.flightProvider.flights = @{
            MSID_FLIGHT_ENABLE_DPOP_ACQUISITION_PARITY: @YES,
            MSID_FLIGHT_BROWSER_CORE_DISABLE_REQ_CNF_VALIDATION: disableLegacyValidation
        };
        for (NSDictionary *invalidFields in @[
            @{MSID_OAUTH2_TOKEN_TYPE: @"Bearer", MSID_OAUTH2_REQUEST_CONFIRMATION: MSALCIAMDPoPKeyId},
            @{MSID_OAUTH2_TOKEN_TYPE: @"Pop", MSID_OAUTH2_REQUEST_CONFIRMATION: MSALCIAMDPoPKeyId},
            @{MSID_OAUTH2_TOKEN_TYPE: @"", MSID_OAUTH2_REQUEST_CONFIRMATION: MSALCIAMDPoPKeyId},
            @{MSID_OAUTH2_TOKEN_TYPE: MSID_OAUTH2_DPOP, MSID_OAUTH2_REQUEST_CONFIRMATION: @"key-x"}
        ])
        {
            [self resetApplicationAndTransport];
            [self seedTokenForScheme:[MSIDAuthenticationScheme new] accessToken:@"cached-bearer-token"];
            NSMutableDictionary *json = [[self tokenJSONWithAccessToken:@"must-not-be-returned"
                                                              tokenType:MSID_OAUTH2_DPOP
                                                           confirmation:MSALCIAMDPoPKeyId] mutableCopy];
            [json addEntriesFromDictionary:invalidFields];
            [self enqueueResponses:@[[MSIDTestURLResponse oidcResponseForAuthority:MSALCIAMDPoPAuthorityURL],
                                     [self refreshResponseWithJSON:json]]];
            NSError *error = nil;

            MSALResult *result = [self acquireSilentForAccount:self.account forceRefresh:YES error:&error];

            XCTAssertNil(result);
            XCTAssertEqualObjects(error.domain, MSALErrorDomain);
            XCTAssertEqual(error.code, MSALErrorInternal);
            XCTAssertEqualObjects(error.userInfo[MSALErrorDescriptionKey], @"DPoP response type or key association is invalid.");
            XCTAssertNil([self cachedTokenForScheme:self.nativeScheme]);
            XCTAssertTrue([MSIDTestURLSession noResponsesLeft]);
            XCTAssertEqual(self.browserRequestCount, 0U);
        }
    }
}

- (void)testCIAMAcquisition_whenParityIsAbsentOrDisabled_shouldBlockCodeAndRefreshButPreserveCacheHits
{
    for (NSNumber *hasProvider in @[@NO, @YES])
    {
        self.flightProvider.flights = @{MSID_FLIGHT_ENABLE_DPOP_ACQUISITION_PARITY: @NO};
        MSIDFlightManager.sharedInstance.flightProvider = hasProvider.boolValue ? self.flightProvider : nil;
        [self resetApplicationAndTransport];
        [self seedTokenForScheme:[MSIDAuthenticationScheme new] accessToken:@"cached-bearer-token"];
        XCTAssertTrue(self.nativeScheme.requiresBroker);
        NSError *error = nil;

        XCTAssertNil([self acquireInteractiveWithError:&error]);
        XCTAssertEqualObjects(error.domain, MSALErrorDomain);
        XCTAssertEqual(error.code, MSALErrorInternal);
        XCTAssertTrue([MSIDTestURLSession noResponsesLeft]);
        XCTAssertEqual(self.browserRequestCount, 0U);

        error = nil;
        XCTAssertNil([self acquireSilentForAccount:self.account forceRefresh:YES error:&error]);
        XCTAssertEqual(error.code, MSALErrorInteractionRequired);
        XCTAssertTrue([MSIDTestURLSession noResponsesLeft]);

        [self seedTokenForScheme:self.nativeScheme accessToken:@"previously-cached-dpop-token"];
        error = nil;
        MSALResult *result = [self acquireSilentForAccount:self.account forceRefresh:NO error:&error];
        XCTAssertNotNil(result);
        XCTAssertNil(error);
        XCTAssertEqualObjects(result.accessToken, @"previously-cached-dpop-token");
        XCTAssertTrue([MSIDTestURLSession noResponsesLeft]);
        XCTAssertEqual(self.browserRequestCount, 0U);
    }
}

- (void)testCIAMSilent_whenNonceIsRequired_shouldReturnTerminalErrorWithoutDowngradeOrBrowser
{
    [self assertCallerProofChallenge:MSID_OAUTH2_ERROR_USE_DPOP_NONCE interactive:NO];
}

- (void)testCIAMSilent_whenProofIsInvalid_shouldReturnTerminalErrorWithoutDowngradeOrBrowser
{
    [self assertCallerProofChallenge:MSID_OAUTH2_ERROR_INVALID_DPOP_PROOF interactive:NO];
}

- (void)testCIAMInteractive_whenCodeRedemptionRequiresNonce_shouldReturnTerminalErrorWithoutAdditionalBrowser
{
    [self assertCallerProofChallenge:MSID_OAUTH2_ERROR_USE_DPOP_NONCE interactive:YES];
}

- (void)testCIAMInteractive_whenCodeRedemptionRejectsProof_shouldReturnTerminalErrorWithoutAdditionalBrowser
{
    [self assertCallerProofChallenge:MSID_OAUTH2_ERROR_INVALID_DPOP_PROOF interactive:YES];
}

- (void)assertCallerProofChallenge:(NSString *)challenge interactive:(BOOL)interactive
{
    NSDictionary *responseJSON = @{
        @"error": challenge,
        @"error_description": MSALCIAMDPoPCallerProofErrorDescription
    };
    MSIDTestURLResponse *response = nil;
    if (interactive)
    {
        [self prepareAuthorizationCodeResponseWithJSON:responseJSON];
        response = self.authorizationCodeResponse;
    }
    else
    {
        [self seedTokenForScheme:[MSIDAuthenticationScheme new] accessToken:@"cached-bearer-token"];
        response = [self refreshResponseWithJSON:responseJSON];
    }
    [response setResponseURL:response->_requestURL.absoluteString code:400 headerFields:@{@"DPoP-Nonce": @"synthetic-nonce"}];
    [self enqueueResponses:@[[MSIDTestURLResponse oidcResponseForAuthority:MSALCIAMDPoPAuthorityURL], response]];
    NSError *error = nil;

    MSALResult *result = interactive ? [self acquireInteractiveWithError:&error]
                                    : [self acquireSilentForAccount:self.account forceRefresh:YES error:&error];

    XCTAssertNil(result);
    XCTAssertEqualObjects(error.domain, MSALErrorDomain);
    XCTAssertEqual(error.code, MSALErrorInternal);
    XCTAssertEqualObjects(error.userInfo[MSALOAuthErrorKey], challenge);
    XCTAssertEqualObjects(error.userInfo[MSALErrorDescriptionKey], MSALCIAMDPoPCallerProofErrorDescription);
    NSError *underlyingError = error.userInfo[NSUnderlyingErrorKey];
    XCTAssertNotNil(underlyingError);
    XCTAssertEqualObjects(underlyingError.userInfo[MSALOAuthErrorKey], challenge);
    XCTAssertEqualObjects(underlyingError.userInfo[MSALErrorDescriptionKey], MSALCIAMDPoPCallerProofErrorDescription);
    XCTAssertNil([self cachedTokenForScheme:self.nativeScheme]);
    XCTAssertTrue([MSIDTestURLSession noResponsesLeft]);
    XCTAssertEqual(self.browserRequestCount, interactive ? 1U : 0U);
    XCTAssertNil([self.application valueForKey:@"popManager"]);
}

- (void)resetApplicationAndTransport
{
    [MSIDTestURLSession clearResponses];
    [MSIDAuthority.openIdConfigurationCache removeAllObjects];
    [[MSIDLRUCache sharedInstance] removeAllObjects:nil];
    self.dataSource = [MSIDTestCacheDataSource new];
    self.application = [self createApplication];
}

- (void)enqueueResponses:(NSArray<MSIDTestURLResponse *> *)responses
{
    NSDictionary *metadata = [MSIDRequestParameters new].appRequestMetadata;
    for (MSIDTestURLResponse *response in responses)
    {
        NSMutableDictionary *headers = [response->_requestHeaders mutableCopy];
        headers[MSID_APP_NAME_KEY] = metadata[MSID_APP_NAME_KEY];
        headers[MSID_APP_VER_KEY] = metadata[MSID_APP_VER_KEY];
        [response setRequestHeaders:headers];
    }
    [MSIDTestURLSession addResponses:responses];
}

- (MSALPublicClientApplication *)createApplication
{
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                              redirectUri:UNIT_TEST_DEFAULT_REDIRECT_URI
                                                                                                authority:self.authority];
    NSError *error = nil;
    MSALPublicClientApplication *application = [MSALPublicClientApplication applicationWithConfiguration:config
                                                                                    tokenCacheDataSource:self.dataSource
                                                                                                   error:&error];
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    XCTAssertFalse(self.authority.msidAuthority.supportsBrokeredAuthentication);
    return application;
}

- (NSOrderedSet<NSString *> *)allScopes
{
    return [NSOrderedSet orderedSetWithArray:@[@"scope.one", @"openid", @"profile", @"offline_access"]];
}

- (MSALAccount *)account
{
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:DEFAULT_TEST_HOME_ACCOUNT_ID
                                                                     objectId:DEFAULT_TEST_UID
                                                                     tenantId:DEFAULT_TEST_UTID];
    return [[MSALAccount alloc] initWithUsername:DEFAULT_TEST_ID_TOKEN_USERNAME
                                    homeAccountId:accountId
                                      environment:self.authority.msidAuthority.environment
                                   tenantProfiles:nil];
}

- (MSIDAuthenticationScheme *)nativeScheme
{
    return [self.scheme createMSIDAuthenticationSchemeWithParams:[self.scheme getSchemeParameters:nil]];
}

- (MSIDConfiguration *)configurationForScheme:(MSIDAuthenticationScheme *)scheme
{
    MSIDConfiguration *configuration = [[MSIDConfiguration alloc] initWithAuthority:self.authority.msidAuthority
                                                                       redirectUri:UNIT_TEST_DEFAULT_REDIRECT_URI
                                                                          clientId:UNIT_TEST_CLIENT_ID
                                                                            target:@"scope.one"];
    configuration.authScheme = scheme;
    return configuration;
}

- (NSDictionary *)tokenJSONWithAccessToken:(NSString *)accessToken tokenType:(NSString *)tokenType confirmation:(nullable NSString *)confirmation
{
    NSMutableDictionary *json = [@{
        @"access_token": accessToken,
        @"refresh_token": MSALCIAMDPoPRefreshToken,
        @"expires_in": @"3600",
        @"id_token": [MSIDTestIdTokenUtil defaultV2IdToken],
        @"client_info": [@{@"uid": DEFAULT_TEST_UID, @"utid": DEFAULT_TEST_UTID} msidBase64UrlJson],
        @"scope": self.allScopes.msidToString,
        @"token_type": tokenType
    } mutableCopy];
    if (confirmation)
    {
        json[MSID_OAUTH2_REQUEST_CONFIRMATION] = confirmation;
    }
    return json;
}

- (void)seedTokenForScheme:(MSIDAuthenticationScheme *)scheme accessToken:(NSString *)accessToken
{
    MSIDCIAMOauth2Factory *factory = [MSIDCIAMOauth2Factory new];
    NSDictionary *json = [self tokenJSONWithAccessToken:accessToken
                                              tokenType:MSIDAuthSchemeParamFromType(scheme.authScheme)
                                           confirmation:scheme.accessToken.kid];
    NSError *error = nil;
    MSIDTokenResponse *response = [factory tokenResponseFromJSON:json context:nil error:&error];
    XCTAssertNotNil(response);
    XCTAssertNil(error);
    XCTAssertTrue([self.application.tokenCache saveTokensWithConfiguration:[self configurationForScheme:scheme]
                                                                   response:response
                                                                    factory:factory
                                                                    context:nil
                                                                      error:&error]);
    XCTAssertNil(error);
}

- (MSIDAccessToken *)cachedTokenForScheme:(MSIDAuthenticationScheme *)scheme
{
    MSIDAccountIdentifier *accountId = [[MSIDAccountIdentifier alloc] initWithDisplayableId:nil homeAccountId:DEFAULT_TEST_HOME_ACCOUNT_ID];
    NSError *error = nil;
    MSIDAccessToken *token = [self.application.tokenCache getAccessTokenForAccount:accountId
                                                                     configuration:[self configurationForScheme:scheme]
                                                                           context:nil
                                                                             error:&error];
    XCTAssertNil(error);
    return token;
}

- (void)prepareAuthorizationCodeResponseWithJSON:(NSDictionary *)json
{
    self.authorizationCodeResponse = [MSIDTestURLResponse authCodeResponse:MSALCIAMDPoPAuthorizationCode
                                                                 authority:MSALCIAMDPoPAuthorityURL
                                                                     query:nil
                                                                    scopes:self.allScopes
                                                                clientInfo:@{@"uid": DEFAULT_TEST_UID, @"utid": DEFAULT_TEST_UTID}
                                                                    claims:nil];
    NSMutableDictionary *body = [self.authorizationCodeResponse->_requestParamsBody mutableCopy];
    [body addEntriesFromDictionary:[self.scheme getSchemeParameters:nil]];
    [self.authorizationCodeResponse setUrlFormEncodedBody:body];
    [self.authorizationCodeResponse setResponseJSON:json];
}

- (MSIDTestURLResponse *)refreshResponseWithJSON:(NSDictionary *)json
{
    MSIDTestURLResponse *response = [MSIDTestURLResponse rtResponseForScopes:self.allScopes
                                                                   authority:MSALCIAMDPoPAuthorityURL
                                                                    tenantId:DEFAULT_TEST_UTID
                                                                         uid:DEFAULT_TEST_UID
                                                                        user:self.account
                                                                      claims:nil];
    NSMutableDictionary *body = [response->_requestParamsBody mutableCopy];
    body[MSID_OAUTH2_REFRESH_TOKEN] = MSALCIAMDPoPRefreshToken;
    [body addEntriesFromDictionary:[self.scheme getSchemeParameters:nil]];
    [response setUrlFormEncodedBody:body];
    [response setResponseJSON:json];
    return response;
}

- (MSALResult *)acquireInteractiveWithError:(NSError **)error
{
    MSALWebviewParameters *webview = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    webview.webviewType = MSALWebviewTypeWKWebView;
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"scope.one"] webviewParameters:webview];
    parameters.authenticationScheme = self.scheme;
    parameters.promptType = MSALPromptTypeLogin;
    parameters.completionBlockQueue = self.requestedCompletionQueue;
    return [self acquireWithBlock:^(MSALCompletionBlock completionBlock)
    {
        [self.application acquireTokenWithParameters:parameters completionBlock:completionBlock];
    } error:error];
}

- (MSALResult *)acquireSilentForAccount:(MSALAccount *)account forceRefresh:(BOOL)forceRefresh error:(NSError **)error
{
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"scope.one"] account:account];
    parameters.authenticationScheme = self.scheme;
    parameters.forceRefresh = forceRefresh;
    parameters.completionBlockQueue = self.requestedCompletionQueue;
    return [self acquireWithBlock:^(MSALCompletionBlock completionBlock)
    {
        [self.application acquireTokenSilentWithParameters:parameters completionBlock:completionBlock];
    } error:error];
}

- (MSALResult *)acquireWithBlock:(void (^)(MSALCompletionBlock))acquisition error:(NSError **)error
{
    XCTestExpectation *completion = [self expectationWithDescription:@"CIAM acquisition completes exactly once"];
    completion.assertForOverFulfill = YES;
    __block NSUInteger completionCount = 0;
    __block MSALResult *returnedResult = nil;
    __block NSError *returnedError = nil;
    dispatch_queue_t requestedCompletionQueue = self.requestedCompletionQueue;
    acquisition(^(MSALResult *result, NSError *acquireError)
    {
        completionCount += 1;
        if (requestedCompletionQueue)
        {
            XCTAssertEqual(dispatch_get_specific(&MSALCIAMDPoPCompletionQueueKey), (__bridge void *)requestedCompletionQueue);
        }
        returnedResult = result;
        returnedError = acquireError;
        [completion fulfill];
    });
    [self waitForExpectations:@[completion] timeout:5];
    XCTAssertEqual(completionCount, 1U);
    if (error)
    {
        *error = returnedError;
    }
    return returnedResult;
}

@end
