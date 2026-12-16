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
#import "MSIDAccessTokenDPoP.h"
#import "MSIDAssymetricKeyPair.h"
#import "MSIDAssymetricKeyKeychainGenerator.h"
#import "MSIDAuthenticationSchemeDPoP.h"
#import "MSIDDevicePopManager.h"
#import "MSIDTokenResult.h"
#import "MSIDError.h"
#import "MSIDOAuth2Constants.h"
#import "NSData+MSIDExtensions.h"
#import "MSIDTestURLResponse.h"
#import "MSIDTestURLSession.h"
#import "MSIDTestURLSessionDataTask.h"
#import "MSIDAADAuthority.h"
#import "MSIDDefaultTokenCacheAccessor.h"
#import "MSIDTestCacheDataSource.h"
#import "MSIDAccountIdentifier.h"
#import "MSIDConfiguration.h"

static const NSInteger MSALDPoPFixtureIssuedAt = 1700000000;

@interface MSALTestAppDPoPResponseDelegate : NSObject <NSURLSessionDataDelegate>
- (instancetype)initWithCompletion:(void (^)(NSURLResponse *, NSError *))completion;
@end

@interface MSALTestAppDPoPScheme (ResourceTests)
- (instancetype)initWithRequestURL:(NSURL *)url
                        httpMethod:(NSString *)method
                           keyPair:(MSIDAssymetricKeyPair *)keyPair
         resourceValidationEnabled:(BOOL)resourceValidationEnabled
                             error:(NSError **)error;
- (void)setBindingValidationEnabled:(BOOL)enabled;
- (void)sendResourceRequest:(NSURLRequest *)request
                completion:(void (^)(NSURLResponse *, NSError *))completion;
- (NSURLSession *)resourceSessionWithConfiguration:(NSURLSessionConfiguration *)configuration
                                          delegate:(id<NSURLSessionDataDelegate>)delegate;
- (NSDictionary *)authorizationHeadersForToken:(NSString *)accessToken
                                        signer:(MSIDAssymetricKeyPair *)signer
                                         nonce:(NSString *)nonce
                                         error:(NSError **)error;
- (MSIDAssymetricKeyPair *)ephemeralProofKeyPairWithError:(NSError **)error;
- (NSNumber *)proofIssuedAt;
@end

@interface MSALTestAppDPoPFixtureDataTask : MSIDTestURLSessionDataTask
@property (nonatomic, weak) id<NSURLSessionDataDelegate> responseDelegate;
@property (nonatomic, weak) MSIDTestURLSession *responseSession;
@property (nonatomic) MSIDTestURLResponse *fixture;
@property (nonatomic) BOOL duplicateResponses;
@property (nonatomic) NSUInteger resumeCount;
@property (nonatomic) NSUInteger dispositionCount;
@property (nonatomic) NSURLSessionResponseDisposition disposition;
@end

@implementation MSALTestAppDPoPFixtureDataTask

- (void)resume
{
    self.resumeCount++;
    id<NSURLSessionDataDelegate> delegate = self.responseDelegate;
    NSURLSession *session = (NSURLSession *)self.responseSession;
    NSURLSessionDataTask *task = (NSURLSessionDataTask *)self;
    NSError *error = self.fixture ? self.fixture->_error : nil;
    NSURLResponse *response = self.fixture ? self.fixture->_response : nil;
    if (response && !error)
    {
        [delegate URLSession:session dataTask:task didReceiveResponse:response
           completionHandler:^(NSURLSessionResponseDisposition disposition)
        {
            self.dispositionCount++;
            self.disposition = disposition;
        }];
        error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil];
    }
    [delegate URLSession:session task:task didCompleteWithError:error];
    if (self.duplicateResponses)
    {
        [delegate URLSession:session task:task didCompleteWithError:error];
    }
}

@end

@interface MSIDTestURLSession (DPoPResourceTests)
- (void)finishTasksAndInvalidate;
@end

@interface MSALTestAppDPoPFixtureSession : MSIDTestURLSession
@property (nonatomic, copy) MSIDTestURLResponse *(^responseProvider)(NSURLRequest *);
@property (nonatomic) BOOL failTaskCreation;
@property (nonatomic) BOOL duplicateResponses;
@property (nonatomic) NSUInteger invalidationCount;
@property (nonatomic) NSUInteger taskCreationCount;
@property (nonatomic) MSALTestAppDPoPFixtureDataTask *task;
@end

@implementation MSALTestAppDPoPFixtureSession

- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
{
    self.taskCreationCount++;
    if (self.failTaskCreation)
    {
        return nil;
    }
    self.task = [[MSALTestAppDPoPFixtureDataTask alloc] initWithRequest:request delegate:self.delegate session:self];
    self.task.responseDelegate = self.delegate;
    self.task.responseSession = self;
    self.task.fixture = self.responseProvider(request);
    self.task.duplicateResponses = self.duplicateResponses;
    return (NSURLSessionDataTask *)self.task;
}

- (void)finishTasksAndInvalidate
{
    self.invalidationCount++;
    [super finishTasksAndInvalidate];
}

@end

@interface MSALTestAppDPoPFixtureScheme : MSALTestAppDPoPScheme
@property (nonatomic) NSMutableArray<MSIDTestURLResponse *> *responses;
@property (nonatomic) NSMutableArray<NSURLRequest *> *requests;
@property (nonatomic) NSMutableArray<MSALTestAppDPoPFixtureSession *> *sessions;
@property (nonatomic) NSMutableArray<NSURLSessionConfiguration *> *configurations;
@property (nonatomic) MSIDAssymetricKeyPair *negativeKeyFixture;
@property (nonatomic) MSIDAssymetricKeyPair *negativeKeyPair;
@property (nonatomic) BOOL duplicateResponses;
@property (nonatomic) BOOL failTaskCreation;
@property (nonatomic) BOOL failKeyGeneration;
@property (nonatomic) NSInteger issuedAt;
- (MSIDTestURLResponse *)responseForRequest:(NSURLRequest *)request;
@end

@implementation MSALTestAppDPoPFixtureScheme

- (NSURLSession *)resourceSessionWithConfiguration:(NSURLSessionConfiguration *)configuration
                                          delegate:(id<NSURLSessionDataDelegate>)delegate
{
    self.configurations = self.configurations ?: [NSMutableArray new];
    [self.configurations addObject:configuration];
    MSALTestAppDPoPFixtureSession *session = [[MSALTestAppDPoPFixtureSession alloc] initWithDelegate:delegate delegateQueue:nil];
    session.failTaskCreation = self.failTaskCreation;
    session.duplicateResponses = self.duplicateResponses;
    __weak MSALTestAppDPoPFixtureScheme *weakSelf = self;
    session.responseProvider = ^MSIDTestURLResponse *(NSURLRequest *request)
    {
        return [weakSelf responseForRequest:request];
    };
    self.sessions = self.sessions ?: [NSMutableArray new];
    [self.sessions addObject:session];
    return (NSURLSession *)session;
}

- (MSIDTestURLResponse *)responseForRequest:(NSURLRequest *)request
{
    self.requests = self.requests ?: [NSMutableArray new];
    [self.requests addObject:request];
    MSIDTestURLResponse *fixture = self.responses.firstObject;
    if (fixture)
    {
        [self.responses removeObjectAtIndex:0];
    }
    return fixture;
}

- (MSIDAssymetricKeyPair *)ephemeralProofKeyPairWithError:(NSError **)error
{
    if (self.failKeyGeneration)
    {
        return nil;
    }
    self.negativeKeyPair = self.negativeKeyFixture ?: [super ephemeralProofKeyPairWithError:error];
    return self.negativeKeyPair;
}

- (NSNumber *)proofIssuedAt
{
    self.issuedAt = self.issuedAt ?: MSALDPoPFixtureIssuedAt;
    return @(self.issuedAt++);
}

@end

@interface MSALTestAppDPoPEnforcingResourceScheme : MSALTestAppDPoPFixtureScheme
// The synthetic resource's trusted token-to-key registration is independent of request headers.
@property (nonatomic) MSIDAssymetricKeyPair *boundKeyPair;
@property (nonatomic, copy) NSString *acceptedAccessToken;
@property (nonatomic) NSMutableSet<NSString *> *acceptedProofIdentifiers;
@property (nonatomic) NSMutableArray<NSNumber *> *statuses;
@end

@implementation MSALTestAppDPoPEnforcingResourceScheme

- (MSIDTestURLResponse *)responseForRequest:(NSURLRequest *)request
{
    self.requests = self.requests ?: [NSMutableArray new];
    self.statuses = self.statuses ?: [NSMutableArray new];
    self.acceptedProofIdentifiers = self.acceptedProofIdentifiers ?: [NSMutableSet new];
    [self.requests addObject:request];
    NSString *proof = [request valueForHTTPHeaderField:@"DPoP"];
    NSArray<NSString *> *parts = [proof componentsSeparatedByString:@"."];
    BOOL accepted = [[request valueForHTTPHeaderField:@"Authorization"]
                     isEqualToString:[@"DPoP " stringByAppendingString:self.acceptedAccessToken]] && parts.count == 3;
    if (accepted)
    {
        NSData *headerData = [NSData msidDataFromBase64UrlEncodedString:parts[0]];
        NSData *payloadData = [NSData msidDataFromBase64UrlEncodedString:parts[1]];
        id header = headerData ? [NSJSONSerialization JSONObjectWithData:headerData options:0 error:nil] : nil;
        id payload = payloadData ? [NSJSONSerialization JSONObjectWithData:payloadData options:0 error:nil] : nil;
        accepted = [header isKindOfClass:NSDictionary.class] && [payload isKindOfClass:NSDictionary.class];
        if (accepted)
        {
            id jwk = header[@"jwk"];
            id identifier = payload[@"jti"];
            id issuedAt = payload[@"iat"];
            NSString *expectedHash = [[[self.acceptedAccessToken dataUsingEncoding:NSUTF8StringEncoding] msidSHA256]
                                      msidBase64UrlEncodedString];
            accepted = [header[@"typ"] isEqual:@"dpop+jwt"] && [header[@"alg"] isEqual:@"RS256"] &&
                [jwk isKindOfClass:NSDictionary.class] && [jwk[@"kty"] isEqual:@"RSA"] &&
                [jwk[@"n"] isEqual:self.boundKeyPair.keyModulus] && [jwk[@"e"] isEqual:self.boundKeyPair.keyExponent] &&
                !jwk[@"d"] && [payload[@"ath"] isEqual:expectedHash] &&
                [payload[@"htm"] isEqual:request.HTTPMethod] && [payload[@"htu"] isEqual:@"https://example.invalid/api"] &&
                [identifier isKindOfClass:NSString.class] && [identifier length] > 0 &&
                ![self.acceptedProofIdentifiers containsObject:identifier] &&
                [issuedAt isKindOfClass:NSNumber.class] &&
                [issuedAt integerValue] >= MSALDPoPFixtureIssuedAt &&
                [issuedAt integerValue] <= MSALDPoPFixtureIssuedAt + 60;
            if (accepted)
            {
                NSData *input = [[NSString stringWithFormat:@"%@.%@", parts[0], parts[1]] dataUsingEncoding:NSUTF8StringEncoding];
                NSData *signature = [NSData msidDataFromBase64UrlEncodedString:parts[2]];
                accepted = signature && SecKeyVerifySignature(self.boundKeyPair.publicKeyRef,
                                                              kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256,
                                                              (__bridge CFDataRef)input,
                                                              (__bridge CFDataRef)signature, NULL);
                if (accepted)
                {
                    [self.acceptedProofIdentifiers addObject:identifier];
                }
            }
        }
    }
    NSInteger status = accepted ? 204 : 401;
    [self.statuses addObject:@(status)];
    NSDictionary *headers = accepted ? @{} : @{@"WWW-Authenticate": @"DPoP error=\"invalid_dpop_proof\""};
    MSIDTestURLResponse *response = [MSIDTestURLResponse new];
    [response setResponseURL:request.URL.absoluteString code:status headerFields:headers];
    return response;
}

@end

@interface MSALTestAppDPoPFixtureKeyPair : MSIDAssymetricKeyPair
@property (nonatomic, copy) NSString *fixtureJwk;
@end

@implementation MSALTestAppDPoPFixtureKeyPair

- (NSString *)stkJwk
{
    return self.fixtureJwk;
}

@end

@interface MSALTestAppDPoPSchemeTests : XCTestCase
@property (nonatomic) MSIDAssymetricKeyPair *keyPair;
@property (nonatomic) MSIDDevicePopManager *popManager;
@property (nonatomic) MSALTestAppDPoPScheme *scheme;
@end

@implementation MSALTestAppDPoPSchemeTests

@synthesize keyPair = _keyPair;
@synthesize scheme = _scheme;

- (void)setUp
{
    [super setUp];
    self.continueAfterFailure = NO;
    self.popManager = [MSIDDevicePopManager new];
}

- (MSIDAssymetricKeyPair *)newFixtureKeyPair
{
    NSError *error = nil;
    MSIDAssymetricKeyPair *keyPair = [[MSIDAssymetricKeyKeychainGenerator new] generateEphemeralKeyPair:&error];
    XCTAssertNotNil(keyPair);
    XCTAssertNil(error);
    return keyPair;
}

- (MSIDAssymetricKeyPair *)keyPair
{
    if (!_keyPair)
    {
        _keyPair = [self newFixtureKeyPair];
    }
    return _keyPair;
}

- (MSALTestAppDPoPScheme *)scheme
{
    if (!_scheme)
    {
        _scheme = [self newRequestScheme];
    }
    return _scheme;
}

- (MSALTestAppDPoPFixtureScheme *)newRequestScheme
{
    NSError *error = nil;
    MSALTestAppDPoPFixtureScheme *scheme = [[MSALTestAppDPoPFixtureScheme alloc] initWithRequestURL:[NSURL URLWithString:@"https://EXAMPLE.invalid:443/api?query=value#fragment"]
                                                                                     httpMethod:@"post" keyPair:self.keyPair error:&error];
    XCTAssertNotNil(scheme);
    XCTAssertNil(error);
    return scheme;
}

- (MSIDAccessTokenWithAuthScheme *)accessToken
{
    MSIDAccessTokenWithAuthScheme *token = [MSIDAccessTokenDPoP new];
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
    XCTAssertEqualObjects(payload[@"iat"], @(MSALDPoPFixtureIssuedAt));
    XCTAssertTrue([self verifyProof:proof publicKey:self.keyPair.publicKeyRef]);
    NSURLRequest *request = [self.scheme resourceRequestWithError:&error];
    XCTAssertNotNil(request);
    XCTAssertEqualObjects(request.HTTPMethod, @"POST");
    XCTAssertEqualObjects(request.URL.query, @"query=value");
    XCTAssertEqualObjects([request valueForHTTPHeaderField:@"DPoP"], proof);
    XCTAssertEqualObjects(self.scheme.authorizationHeaders, headers);
}

- (void)testCallerKey_whenJwkIsMalformedOrNotRSA_shouldRejectPreparationAndProof
{
    MSALTestAppDPoPFixtureKeyPair *keyPair = [[MSALTestAppDPoPFixtureKeyPair alloc]
        initWithPrivateKey:self.keyPair.privateKeyRef publicKey:self.keyPair.publicKeyRef privateKeyDict:@{}];
    XCTAssertNotNil(keyPair);
    for (NSString *jwk in @[@"not-json", @"[]", @"null", @"{}", @"{\"kty\":\"EC\"}", @"{\"kty\":[]}"])
    {
        keyPair.fixtureJwk = jwk;
        NSError *error = nil;
        MSALTestAppDPoPScheme *scheme = [[MSALTestAppDPoPScheme alloc]
            initWithRequestURL:[NSURL URLWithString:@"https://example.invalid/api"]
                    httpMethod:@"GET" keyPair:keyPair error:&error];
        XCTAssertNotNil(scheme);
        XCTAssertNil(error);
        XCTAssertNil([scheme getSchemeParameters:nil]);
        XCTAssertNil([scheme getClientAccessToken:[self accessToken] popManager:nil error:&error]);
        XCTAssertEqual(error.code, MSIDErrorServerInvalidResponse);
        XCTAssertNil(scheme.authorizationHeaders);
        error = nil;
        XCTAssertNil([scheme authorizationHeadersForToken:[self accessToken].accessToken signer:keyPair nonce:nil error:&error]);
        XCTAssertEqual(error.code, MSIDErrorInvalidInternalParameter);
    }
}

- (void)testBindingIntegration_whenFreshAndReopenedCachedTokens_shouldEnforceTheTrustedProofKey
{
    MSIDAccessTokenWithAuthScheme *fresh = [self accessToken];
    fresh.environment = @"login.microsoftonline.com";
    fresh.realm = @"test-tenant";
    fresh.clientId = @"test-client";
    fresh.accountIdentifier = [[MSIDAccountIdentifier alloc] initWithDisplayableId:nil homeAccountId:@"test-account.test-tenant"];
    fresh.scopes = [NSOrderedSet orderedSetWithObject:@"scope.one"];
    fresh.expiresOn = [NSDate dateWithTimeIntervalSinceNow:3600];
    XCTAssertFalse(fresh.createdFromCacheItem);
    MSIDTestCacheDataSource *dataSource = [MSIDTestCacheDataSource new];
    MSIDDefaultTokenCacheAccessor *cache = [[MSIDDefaultTokenCacheAccessor alloc] initWithDataSource:dataSource otherCacheAccessors:nil];
    NSError *error = nil;
    XCTAssertTrue([cache saveToken:fresh context:nil error:&error]);
    XCTAssertNil(error);
    cache = [[MSIDDefaultTokenCacheAccessor alloc] initWithDataSource:dataSource otherCacheAccessors:nil];
    MSIDAADAuthority *nativeAuthority = [[MSIDAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://login.microsoftonline.com/test-tenant"]
                                                                 rawTenant:nil context:nil error:nil];
    MSIDConfiguration *configuration = [[MSIDConfiguration alloc] initWithAuthority:nativeAuthority
                                                                       redirectUri:@"test-app://auth"
                                                                          clientId:@"test-client"
                                                                            target:@"scope.one"];
    configuration.authScheme = [self.scheme createMSIDAuthenticationSchemeWithParams:[self.scheme getSchemeParameters:self.popManager]];
    MSIDAccessToken *cached = [cache getAccessTokenForAccount:fresh.accountIdentifier configuration:configuration context:nil error:&error];
    XCTAssertNotNil(cached);
    XCTAssertNil(error);
    XCTAssertTrue(cached.createdFromCacheItem);
    MSALAADAuthority *authority = [[MSALAADAuthority alloc] initWithURL:nativeAuthority.url error:nil];
    [self assertResourceBindingForTokens:@[fresh, cached] authority:authority];
}

- (void)assertResourceBindingForTokens:(NSArray<MSIDAccessToken *> *)tokens authority:(MSALAADAuthority *)authority
{
    NSError *error = nil;
    for (MSIDAccessToken *token in tokens)
    {
        MSALTestAppDPoPEnforcingResourceScheme *requestScheme = [[MSALTestAppDPoPEnforcingResourceScheme alloc]
            initWithRequestURL:[NSURL URLWithString:@"https://example.invalid/api?query=value"]
                    httpMethod:@"POST" keyPair:self.keyPair error:&error];
        [requestScheme setBindingValidationEnabled:YES];
        MSIDTokenResult *nativeResult = [self tokenResult];
        nativeResult.accessToken = token;
        MSALResult *result = [MSALResult resultWithMSIDTokenResult:nativeResult authority:authority authScheme:requestScheme
                                                     popManager:self.popManager error:&error];
        XCTAssertNotNil(result);
        XCTAssertNil(error);
        XCTAssertEqualObjects(result.accessToken, token.accessToken);
        MSALTestAppDPoPEnforcingResourceScheme *scheme = (MSALTestAppDPoPEnforcingResourceScheme *)result.authScheme;
        scheme.boundKeyPair = self.keyPair;
        scheme.acceptedAccessToken = token.accessToken;
        __block NSUInteger completions = 0;
        [scheme validateResourceBindingWithCompletion:^(NSArray<MSALTestAppDPoPResourceResult *> *results)
        {
            completions++;
            XCTAssertEqual(results.count, 3U);
            XCTAssertEqual(results[0].verdict, MSALTestAppDPoPResourceAccepted);
            XCTAssertEqual(results[1].verdict, MSALTestAppDPoPResourceRejected);
            XCTAssertEqual(results[2].verdict, MSALTestAppDPoPResourceRejected);
        }];
        XCTAssertEqual(completions, 1U);
        XCTAssertEqualObjects(scheme.statuses, (@[@204, @401, @401]));
        XCTAssertEqual(scheme.requests.count, 3U);
        NSString *wrongProof = [scheme.requests[1] valueForHTTPHeaderField:@"DPoP"];
        XCTAssertTrue([self verifyProof:wrongProof publicKey:scheme.negativeKeyPair.publicKeyRef]);
        XCTAssertFalse([self verifyProof:wrongProof publicKey:self.keyPair.publicKeyRef]);
        XCTAssertNil([scheme.requests[2] valueForHTTPHeaderField:@"DPoP"]);
    }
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

- (void)testSchemeWithProfile_whenBrokerOnly_shouldNotRequireAResourceURL
{
    NSError *error = nil;
    MSALTestAppDPoPScheme *scheme = [MSALTestAppDPoPScheme schemeWithProfile:@{@"dpopValidateResource": @NO} error:&error];
    XCTAssertNotNil(scheme);
    XCTAssertNil(error);
    XCTAssertFalse(scheme.resourceValidationEnabled);
    NSDictionary *firstParameters = [scheme getSchemeParameters:nil];
    NSDictionary *secondParameters = [scheme getSchemeParameters:nil];
    XCTAssertNotNil(firstParameters);
    XCTAssertEqualObjects(firstParameters, secondParameters);
    MSIDAuthenticationScheme *nativeScheme = [scheme createMSIDAuthenticationSchemeWithParams:firstParameters];
    XCTAssertNotNil(nativeScheme.accessToken.kid);
    XCTAssertTrue([nativeScheme.accessToken isKindOfClass:MSIDAccessTokenDPoP.class]);
}

- (void)testCallerOwnedKey_whenNoPopManager_shouldProjectRawResultsAndKeepEachCallerIsolated
{
    NSError *error = nil;
    NSDictionary *profile = @{@"dpopValidateResource": @NO};
    MSALTestAppDPoPScheme *scheme = [MSALTestAppDPoPScheme schemeWithProfile:profile error:&error];
    XCTAssertNotNil(scheme);
    XCTAssertNil(error);
    MSIDAuthenticationScheme *nativeScheme = [scheme createMSIDAuthenticationSchemeWithParams:[scheme getSchemeParameters:nil]];
    MSIDTokenResult *tokenResult = [self tokenResult];
    tokenResult.accessToken = nativeScheme.accessToken;
    tokenResult.accessToken.accessToken = @"synthetic-caller-owned-dpop-token";
    MSALAADAuthority *authority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://login.microsoftonline.com/test-tenant"] error:nil];
    MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority
                                                authScheme:scheme popManager:nil error:&error];
    XCTAssertNotNil(result);
    XCTAssertNil(error);
    XCTAssertEqualObjects(result.accessToken, tokenResult.accessToken.accessToken);
    XCTAssertEqualObjects(result.authenticationScheme, MSID_OAUTH2_DPOP);
    XCTAssertEqualObjects(result.authorizationHeader, @"DPoP synthetic-caller-owned-dpop-token");
    XCTAssertNotEqual(result.authScheme, scheme);

    MSALTestAppDPoPScheme *otherCaller = [MSALTestAppDPoPScheme schemeWithProfile:profile error:&error];
    XCTAssertNotNil(otherCaller);
    XCTAssertNil(error);
    MSIDAuthenticationScheme *otherScheme = [otherCaller createMSIDAuthenticationSchemeWithParams:[otherCaller getSchemeParameters:nil]];
    XCTAssertNotEqualObjects(nativeScheme.accessToken.kid, otherScheme.accessToken.kid);
    XCTAssertNil([otherCaller getClientAccessToken:tokenResult.accessToken popManager:nil error:&error]);
    XCTAssertEqual(error.code, MSIDErrorServerInvalidResponse);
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
    [self.scheme setBindingValidationEnabled:YES];
    NSError *error = nil;
    MSALResult *first = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority authScheme:self.scheme popManager:self.popManager error:&error];
    XCTAssertNotNil(first);
    MSALTestAppDPoPScheme *firstScheme = (MSALTestAppDPoPScheme *)first.authScheme;
    NSDictionary *firstHeaders = firstScheme.authorizationHeaders;
    XCTAssertTrue(firstScheme.bindingValidationEnabled);

    MSIDTokenResult *secondTokenResult = [self tokenResult];
    secondTokenResult.accessToken.accessToken = @"second-opaque-test-token";
    MSALResult *second = [MSALResult resultWithMSIDTokenResult:secondTokenResult authority:authority authScheme:self.scheme popManager:self.popManager error:&error];
    XCTAssertNotNil(second);
    XCTAssertNil(error);
    XCTAssertNotEqual(first.authScheme, second.authScheme);
    XCTAssertNotEqual(first.authScheme, self.scheme);
    XCTAssertNil(self.scheme.authorizationHeaders);
    MSALTestAppDPoPScheme *secondScheme = (MSALTestAppDPoPScheme *)second.authScheme;
    XCTAssertTrue(secondScheme.bindingValidationEnabled);
    NSDictionary *firstProof = [self decodePart:1 proof:firstHeaders[@"DPoP"]];
    NSDictionary *secondProof = [self decodePart:1 proof:secondScheme.authorizationHeaders[@"DPoP"]];
    XCTAssertNotEqualObjects(firstProof[@"jti"], secondProof[@"jti"]);
    XCTAssertEqualObjects(firstScheme.authorizationHeaders, firstHeaders);
    XCTAssertEqualObjects(firstHeaders[@"Authorization"], [@"DPoP " stringByAppendingString:tokenResult.accessToken.accessToken]);
    XCTAssertEqualObjects(secondScheme.authorizationHeaders[@"Authorization"], @"DPoP second-opaque-test-token");
    XCTAssertEqualObjects(first.accessToken, tokenResult.accessToken.accessToken);
    XCTAssertEqualObjects(second.accessToken, secondTokenResult.accessToken.accessToken);
}

- (void)testMSALResult_whenTokenProjectionFails_shouldReturnErrorInsteadOfEmptySuccess
{
    MSALAADAuthority *authority = [[MSALAADAuthority alloc] initWithURL:[NSURL URLWithString:@"https://login.microsoftonline.com/test-tenant"] error:nil];
    for (MSALTestAppDPoPScheme *scheme in @[self.scheme, [self brokerOnlyScheme]])
    {
        for (NSString *invalidField in @[@"key", @"type", @"blank", @"missing"])
        {
            MSIDTokenResult *tokenResult = [self tokenResult];
            tokenResult.correlationId = [NSUUID UUID];
            if ([invalidField isEqualToString:@"key"])
            {
                tokenResult.accessToken.kid = @"different-test-binding";
            }
            else if ([invalidField isEqualToString:@"type"])
            {
                tokenResult.accessToken.tokenType = @"Bearer";
            }
            else if ([invalidField isEqualToString:@"blank"])
            {
                tokenResult.accessToken.accessToken = @" \t";
            }
            else
            {
                MSIDAccessToken *missingAccessToken = nil;
                tokenResult.accessToken = missingAccessToken;
            }
            NSError *error = nil;
            MSALResult *result = [MSALResult resultWithMSIDTokenResult:tokenResult authority:authority authScheme:scheme popManager:self.popManager error:&error];
            XCTAssertNil(result);
            XCTAssertEqualObjects(error.domain, MSIDErrorDomain);
            XCTAssertEqual(error.code, MSIDErrorServerInvalidResponse);
            if (!tokenResult.accessToken || [invalidField isEqualToString:@"blank"])
            {
                XCTAssertEqualObjects(error.userInfo[MSIDCorrelationIdKey], tokenResult.correlationId.UUIDString);
            }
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

- (MSIDTestURLResponse *)responseWithStatus:(NSInteger)status headers:(NSDictionary *)headers
{
    MSIDTestURLResponse *response = [MSIDTestURLResponse new];
    [response setResponseURL:@"https://example.invalid/api?query=value" code:status headerFields:headers];
    return response;
}

- (MSALTestAppDPoPFixtureScheme *)preparedSchemeForBinding:(BOOL)binding
{
    MSALTestAppDPoPFixtureScheme *scheme = [self newRequestScheme];
    [scheme setBindingValidationEnabled:binding];
    NSError *error = nil;
    XCTAssertNotNil([scheme getClientAccessToken:[self accessToken] popManager:self.popManager error:&error]);
    XCTAssertNil(error);
    return scheme;
}

- (MSIDTestURLResponse *)nonceResponse:(NSString *)nonce
{
    return [self responseWithStatus:401 headers:@{@"www-authenticate": @"dPoP realm=\"fixture\", error=\"use_dpop_nonce\", algs=\"RS256\"",
                                                  @"dpop-nonce": nonce}];
}

- (MSIDTestURLResponse *)proofRejection
{
    return [self responseWithStatus:401 headers:@{@"WWW-Authenticate": @"DPoP realm=\"fixture\", error=\"invalid_dpop_proof\", algs=\"RS256\""}];
}

- (void)testSchemeWithProfile_whenBindingIsOptedIn_shouldValidateConfiguration
{
    NSError *error = nil;
    NSDictionary *profile = @{@"dpopRequestUrl": @"https://example.invalid/api", @"dpopValidateBinding": @YES};
    MSALTestAppDPoPScheme *scheme = [MSALTestAppDPoPScheme schemeWithProfile:profile error:&error];
    XCTAssertNotNil(scheme);
    XCTAssertNil(error);
    XCTAssertTrue(scheme.bindingValidationEnabled);
    XCTAssertFalse(self.scheme.bindingValidationEnabled);
    for (NSDictionary *invalid in @[@{@"dpopValidateResource": @NO, @"dpopValidateBinding": @YES},
                                     @{@"dpopRequestUrl": @"https://example.invalid", @"dpopValidateBinding": @"YES"}])
    {
        error = nil;
        XCTAssertNil([MSALTestAppDPoPScheme schemeWithProfile:invalid error:&error]);
        XCTAssertEqual(error.code, MSIDErrorInvalidInternalParameter);
    }
}

- (void)testValidateResource_whenNonceIsRequired_shouldRetryOnceWithFreshProofAndSameToken
{
    MSALTestAppDPoPFixtureScheme *scheme = [self preparedSchemeForBinding:NO];
    scheme.duplicateResponses = YES;
    scheme.responses = [@[[self nonceResponse:@"resource-nonce"], [self responseWithStatus:200 headers:@{}]] mutableCopy];
    __block NSUInteger completionCount = 0;
    [scheme validateResourceWithCompletion:^(NSInteger status, NSError *error)
    {
        completionCount++;
        XCTAssertEqual(status, 200);
        XCTAssertNil(error);
    }];
    XCTAssertEqual(completionCount, 1U);
    XCTAssertEqual(scheme.requests.count, 2U);
    NSDictionary *first = [self decodePart:1 proof:[scheme.requests[0] valueForHTTPHeaderField:@"DPoP"]];
    NSDictionary *retry = [self decodePart:1 proof:[scheme.requests[1] valueForHTTPHeaderField:@"DPoP"]];
    XCTAssertNil(first[@"nonce"]);
    XCTAssertEqualObjects(retry[@"nonce"], @"resource-nonce");
    XCTAssertNotEqualObjects(first[@"jti"], retry[@"jti"]);
    XCTAssertGreaterThan([retry[@"iat"] integerValue], [first[@"iat"] integerValue]);
    for (NSURLRequest *request in scheme.requests)
    {
        NSDictionary *payload = [self decodePart:1 proof:[request valueForHTTPHeaderField:@"DPoP"]];
        XCTAssertEqualObjects([request valueForHTTPHeaderField:@"Authorization"], @"DPoP synthetic-dpop-test-value");
        XCTAssertEqualObjects(request.HTTPMethod, @"POST");
        XCTAssertEqualObjects(payload[@"htm"], @"POST");
        XCTAssertEqualObjects(payload[@"htu"], @"https://example.invalid/api");
        XCTAssertEqualObjects(payload[@"ath"], first[@"ath"]);
        XCTAssertTrue([self verifyProof:[request valueForHTTPHeaderField:@"DPoP"] publicKey:self.keyPair.publicKeyRef]);
    }
    XCTAssertNil([scheme resourceRequestWithError:nil]);
    XCTAssertNotNil([scheme getClientAccessToken:[self accessToken] popManager:self.popManager error:nil]);
    scheme.responses = [@[[self responseWithStatus:200 headers:@{}]] mutableCopy];
    [scheme validateResourceWithCompletion:^(NSInteger status, NSError *error)
    {
        completionCount++;
        XCTAssertEqual(status, 200);
        XCTAssertNil(error);
    }];
    XCTAssertEqual(completionCount, 2U);
    NSDictionary *nextAcquisition = [self decodePart:1 proof:[scheme.requests.lastObject valueForHTTPHeaderField:@"DPoP"]];
    XCTAssertNil(nextAcquisition[@"nonce"]);
}

- (void)testValidateBinding_whenEndpointEnforcesProof_shouldKeepBindingAndScopeNonceToEachSignerAttempt
{
    MSALTestAppDPoPFixtureScheme *scheme = [self preparedSchemeForBinding:YES];
    scheme.duplicateResponses = YES;
    scheme.responses = [@[[self nonceResponse:@"matching-nonce"], [self responseWithStatus:204 headers:@{}],
                          [self nonceResponse:@"wrong-key-nonce"], [self proofRejection], [self proofRejection]] mutableCopy];
    __block NSUInteger completionCount = 0;
    [scheme validateResourceBindingWithCompletion:^(NSArray<MSALTestAppDPoPResourceResult *> *results)
    {
        completionCount++;
        XCTAssertEqual(results.count, 3U);
        XCTAssertEqualObjects(results[0].caseName, @"matching-key");
        XCTAssertEqual(results[0].verdict, MSALTestAppDPoPResourceAccepted);
        XCTAssertEqual(results[0].statusCode, 204);
        XCTAssertEqual(results[0].attempts, 2U);
        XCTAssertEqual(results[1].verdict, MSALTestAppDPoPResourceRejected);
        XCTAssertEqual(results[1].attempts, 2U);
        XCTAssertEqual(results[2].verdict, MSALTestAppDPoPResourceRejected);
        XCTAssertEqual(results[2].attempts, 1U);
        NSString *summary = [MSALTestAppDPoPScheme bindingSummaryForResults:results];
        XCTAssertTrue([summary containsString:@"PASS"]);
        XCTAssertTrue([summary containsString:@"issuer binding is not verified"]);
        XCTAssertFalse([summary containsString:[self accessToken].accessToken]);
        XCTAssertFalse([summary containsString:@"wrong-key-nonce"]);
        XCTAssertFalse([summary containsString:self.keyPair.kid]);
        XCTAssertFalse([summary containsString:scheme.authorizationHeaders[@"DPoP"]]);
    }];
    XCTAssertEqual(completionCount, 1U);
    XCTAssertEqual(scheme.requests.count, 5U);
    NSDictionary *binding = [scheme getSchemeParameters:self.popManager];
    NSData *confirmationData = [NSData msidDataFromBase64UrlEncodedString:binding[MSID_OAUTH2_REQUEST_CONFIRMATION]];
    XCTAssertNotNil(confirmationData);
    NSDictionary *confirmation = [NSJSONSerialization JSONObjectWithData:confirmationData options:0 error:nil];
    XCTAssertEqualObjects(binding[MSID_OAUTH2_TOKEN_TYPE], MSID_OAUTH2_DPOP);
    XCTAssertEqualObjects(confirmation[@"kid"], self.keyPair.kid);
    XCTAssertNotEqualObjects(scheme.negativeKeyPair.kid, self.keyPair.kid);
    NSMutableSet *identifiers = [NSMutableSet new];
    for (NSUInteger index = 0; index < scheme.requests.count; index++)
    {
        NSURLRequest *request = scheme.requests[index];
        XCTAssertEqualObjects([request valueForHTTPHeaderField:@"Authorization"], @"DPoP synthetic-dpop-test-value");
        NSString *proof = [request valueForHTTPHeaderField:@"DPoP"];
        if (index == 4)
        {
            XCTAssertNil(proof);
            continue;
        }
        NSDictionary *payload = [self decodePart:1 proof:proof];
        [identifiers addObject:payload[@"jti"]];
        NSArray *nonces = @[[NSNull null], @"matching-nonce", [NSNull null], @"wrong-key-nonce"];
        NSString *expectedNonce = nonces[index] == NSNull.null ? nil : nonces[index];
        XCTAssertEqualObjects(payload[@"nonce"], expectedNonce);
        XCTAssertEqualObjects(payload[@"ath"], [[[[self accessToken].accessToken dataUsingEncoding:NSUTF8StringEncoding] msidSHA256]
                                                msidBase64UrlEncodedString]);
        XCTAssertEqualObjects(payload[@"htm"], @"POST");
        XCTAssertEqualObjects(payload[@"htu"], @"https://example.invalid/api");
        MSIDAssymetricKeyPair *signer = index < 2 ? self.keyPair : scheme.negativeKeyPair;
        NSDictionary *jwk = [self decodePart:0 proof:proof][@"jwk"];
        XCTAssertEqualObjects(jwk[@"n"], signer.keyModulus);
        XCTAssertEqualObjects(jwk[@"e"], signer.keyExponent);
        XCTAssertNil(jwk[@"d"]);
        XCTAssertTrue([self verifyProof:proof publicKey:signer.publicKeyRef]);
        if (index >= 2)
        {
            XCTAssertFalse([self verifyProof:proof publicKey:self.keyPair.publicKeyRef]);
        }
    }
    XCTAssertEqual(identifiers.count, 4U);
    [scheme validateResourceBindingWithCompletion:^(NSArray<MSALTestAppDPoPResourceResult *> *results)
    {
        completionCount++;
        XCTAssertEqual(results[0].verdict, MSALTestAppDPoPResourceInconclusive);
        XCTAssertEqual(results[0].attempts, 0U);
        XCTAssertEqual(results[1].verdict, MSALTestAppDPoPResourceNotRun);
    }];
    XCTAssertEqual(completionCount, 2U);
    XCTAssertEqual(scheme.requests.count, 5U);
}

- (void)testValidateBinding_whenNegativeIsAmbiguousOrAccepted_shouldNeverReportBindingPass
{
    MSIDTestURLResponse *networkFailure = [MSIDTestURLResponse new];
    [networkFailure setError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut
                                            userInfo:@{NSLocalizedDescriptionKey: @"sensitive-network-detail"}]];
    NSArray *scenarios = @[@[[self responseWithStatus:200 headers:@{}]],
                           @[[self responseWithStatus:403 headers:@{@"WWW-Authenticate": @"DPoP error=\"invalid_dpop_proof\""}]],
                           @[[self responseWithStatus:401 headers:@{@"WWW-Authenticate": @"Bearer error=\"invalid_dpop_proof\""}]],
                           @[[self responseWithStatus:401 headers:@{@"WWW-Authenticate": @"DPoP error=\"invalid_token\""}]],
                           @[[self responseWithStatus:401 headers:@{@"WWW-Authenticate": @"DPoP error=\"invalid_token\", error_description=\"ignored, error=invalid_dpop_proof\""}]],
                           @[[self nonceResponse:@"nonce-one"], [self nonceResponse:@"nonce-two"]],
                           @[networkFailure]];
    MSIDAssymetricKeyPair *negativeKeyFixture = [self newFixtureKeyPair];
    for (NSArray *negativeResponses in scenarios)
    {
        MSALTestAppDPoPFixtureScheme *scheme = [self preparedSchemeForBinding:YES];
        scheme.negativeKeyFixture = negativeKeyFixture;
        scheme.responses = [NSMutableArray arrayWithObject:[self responseWithStatus:200 headers:@{}]];
        [scheme.responses addObjectsFromArray:negativeResponses];
        [scheme.responses addObject:[self proofRejection]];
        __block NSUInteger completionCount = 0;
        [scheme validateResourceBindingWithCompletion:^(NSArray<MSALTestAppDPoPResourceResult *> *results)
        {
            completionCount++;
            XCTAssertEqual(results[0].verdict, MSALTestAppDPoPResourceAccepted);
            XCTAssertNotEqual(results[1].verdict, MSALTestAppDPoPResourceRejected);
            NSString *summary = [MSALTestAppDPoPScheme bindingSummaryForResults:results];
            XCTAssertFalse([summary containsString:@"PASS"]);
            XCTAssertFalse([summary containsString:@"sensitive-network-detail"]);
            XCTAssertFalse([summary containsString:@"nonce-one"]);
        }];
        XCTAssertEqual(completionCount, 1U);
        XCTAssertEqual(scheme.requests.count, negativeResponses.count + 2U);
        XCTAssertEqual(scheme.responses.count, 0U);
    }
}

- (void)testValidateBinding_withoutPositiveBaseline_shouldNotExecuteNegativeCases
{
    MSIDTestURLResponse *empty = [MSIDTestURLResponse new];
    MSIDTestURLResponse *nonHTTP = [MSIDTestURLResponse new];
    nonHTTP->_response = [[NSURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://example.invalid/api"]
                                                MIMEType:nil expectedContentLength:0 textEncodingName:nil];
    NSArray *scenarios = @[@[[self responseWithStatus:500 headers:@{}]], @[empty], @[nonHTTP],
                           @[[self nonceResponse:@"first"], [self nonceResponse:@"repeated"]],
                           @[[self responseWithStatus:401 headers:@{@"WWW-Authenticate": @"DPoP error=\"use_dpop_nonce\""}]]];
    for (NSArray *responses in scenarios)
    {
        MSALTestAppDPoPFixtureScheme *scheme = [self preparedSchemeForBinding:YES];
        scheme.responses = [responses mutableCopy];
        scheme.duplicateResponses = YES;
        __block NSUInteger completionCount = 0;
        [scheme validateResourceBindingWithCompletion:^(NSArray<MSALTestAppDPoPResourceResult *> *results)
        {
            completionCount++;
            XCTAssertEqual(results.count, 3U);
            XCTAssertEqual(results[0].verdict, MSALTestAppDPoPResourceInconclusive);
            XCTAssertEqual(results[1].verdict, MSALTestAppDPoPResourceNotRun);
            XCTAssertEqual(results[2].verdict, MSALTestAppDPoPResourceNotRun);
            XCTAssertFalse([[MSALTestAppDPoPScheme bindingSummaryForResults:results] containsString:@"PASS"]);
        }];
        XCTAssertEqual(completionCount, 1U);
        XCTAssertEqual(scheme.requests.count, responses.count);
        XCTAssertNil(scheme.negativeKeyPair);
    }
}

- (void)testValidateBinding_whenMissingProofIsChallengedOrAccepted_shouldNotReportBindingPass
{
    NSArray *responses = @[[self nonceResponse:@"missing-proof-nonce"], [self responseWithStatus:200 headers:@{}]];
    for (MSIDTestURLResponse *response in responses)
    {
        MSALTestAppDPoPFixtureScheme *scheme = [self preparedSchemeForBinding:YES];
        scheme.responses = [@[[self responseWithStatus:200 headers:@{}], [self proofRejection], response] mutableCopy];
        scheme.duplicateResponses = YES;
        __block NSUInteger completionCount = 0;
        [scheme validateResourceBindingWithCompletion:^(NSArray<MSALTestAppDPoPResourceResult *> *results)
        {
            completionCount++;
            MSALTestAppDPoPResourceVerdict expected = response == responses.firstObject
                ? MSALTestAppDPoPResourceInconclusive : MSALTestAppDPoPResourceAccepted;
            XCTAssertEqual(results[2].verdict, expected);
            XCTAssertEqual(results[2].attempts, 1U);
            NSString *summary = [MSALTestAppDPoPScheme bindingSummaryForResults:results];
            XCTAssertFalse([summary containsString:@"PASS"]);
            if (expected == MSALTestAppDPoPResourceAccepted)
            {
                XCTAssertTrue([summary containsString:@"FAIL"]);
            }
        }];
        XCTAssertEqual(completionCount, 1U);
        XCTAssertEqual(scheme.requests.count, 3U);
        XCTAssertNil([scheme.requests.lastObject valueForHTTPHeaderField:@"DPoP"]);
    }
}

- (void)testValidateBinding_whenUnavailable_shouldCompleteOnceWithoutHTTPOrCredentialDetails
{
    MSALTestAppDPoPFixtureScheme *unacquired = [self newRequestScheme];
    [unacquired setBindingValidationEnabled:YES];
    MSALTestAppDPoPFixtureScheme *keyFailure = [self preparedSchemeForBinding:YES];
    keyFailure.failKeyGeneration = YES;
    keyFailure.responses = [@[[self responseWithStatus:200 headers:@{}]] mutableCopy];
    for (MSALTestAppDPoPScheme *scheme in @[unacquired, [self brokerOnlyScheme], keyFailure])
    {
        __block NSUInteger completionCount = 0;
        [scheme validateResourceBindingWithCompletion:^(NSArray<MSALTestAppDPoPResourceResult *> *results)
        {
            completionCount++;
            XCTAssertEqual(results.count, 3U);
            XCTAssertNotEqual(results[1].verdict, MSALTestAppDPoPResourceRejected);
            NSString *summary = [MSALTestAppDPoPScheme bindingSummaryForResults:results];
            XCTAssertFalse([summary containsString:@"PASS"]);
            XCTAssertFalse([summary containsString:[self accessToken].accessToken]);
        }];
        XCTAssertEqual(completionCount, 1U);
    }
    XCTAssertEqual(unacquired.requests.count, 0U);
    XCTAssertEqual(keyFailure.requests.count, 1U);
}

- (void)testValidateResource_whenRedirectedOrResponseOriginChanges_shouldNeverForwardCredentialsOrNonce
{
    MSALTestAppDPoPResponseDelegate *delegate = [[MSALTestAppDPoPResponseDelegate alloc]
        initWithCompletion:^(__unused NSURLResponse *response, __unused NSError *error) {}];
    NSURLRequest *redirectRequest = [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://other.invalid"]];
    MSIDTestURLResponse *redirect = [self responseWithStatus:302 headers:@{@"Location": @"https://other.invalid",
                                                                         @"DPoP-Nonce": @"redirect-nonce"}];
    MSIDTestURLSession *session = [[MSIDTestURLSession alloc] initWithDelegate:delegate delegateQueue:nil];
    MSIDTestURLSessionDataTask *task = [[MSIDTestURLSessionDataTask alloc] initWithRequest:redirectRequest delegate:delegate session:session];
    __block NSUInteger redirectCompletionCount = 0;
    [delegate URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
 willPerformHTTPRedirection:(NSHTTPURLResponse *)redirect->_response newRequest:redirectRequest
     completionHandler:^(NSURLRequest *request)
    {
        redirectCompletionCount++;
        XCTAssertNil(request);
    }];
    XCTAssertEqual(redirectCompletionCount, 1U);
    MSIDTestURLResponse *otherOrigin = [self nonceResponse:@"foreign-nonce"];
    [otherOrigin setResponseURL:@"https://other.invalid/api" code:401
                  headerFields:@{@"WWW-Authenticate": @"DPoP error=\"use_dpop_nonce\"", @"DPoP-Nonce": @"foreign-nonce"}];
    for (MSIDTestURLResponse *response in @[redirect, otherOrigin])
    {
        MSALTestAppDPoPFixtureScheme *attempt = [self preparedSchemeForBinding:NO];
        attempt.responses = [@[response] mutableCopy];
        __block NSUInteger completionCount = 0;
        [attempt validateResourceWithCompletion:^(__unused NSInteger status, NSError *error)
        {
            completionCount++;
            XCTAssertNotNil(error);
        }];
        XCTAssertEqual(completionCount, 1U);
        XCTAssertEqual(attempt.requests.count, 1U);
    }

}

- (void)testResourceTransport_whenHeadersArrive_shouldCancelBodyAndCompleteBeforeCancellationExactlyOnce
{
    MSALTestAppDPoPFixtureScheme *scheme = [self preparedSchemeForBinding:NO];
    scheme.duplicateResponses = YES;
    scheme.responses = [@[[self responseWithStatus:200 headers:@{@"Content-Length": @"4294967296"}]] mutableCopy];
    __block NSUInteger completions = 0;
    [scheme validateResourceWithCompletion:^(NSInteger status, NSError *error)
    {
        completions++;
        XCTAssertEqual(status, 200);
        XCTAssertNil(error);
        MSALTestAppDPoPFixtureSession *session = scheme.sessions.firstObject;
        XCTAssertEqual(session.task.dispositionCount, 1U);
        XCTAssertEqual(session.task.disposition, NSURLSessionResponseCancel);
        XCTAssertNotNil(session.delegate);
    }];
    XCTAssertEqual(completions, 1U);
    XCTAssertEqual(scheme.sessions.count, 1U);
    MSALTestAppDPoPFixtureSession *session = scheme.sessions.firstObject;
    XCTAssertEqual(session.taskCreationCount, 1U);
    XCTAssertEqual(session.task.resumeCount, 1U);
    XCTAssertNil(session.delegate);
    XCTAssertGreaterThan(session.invalidationCount, 0U);
    XCTAssertEqual(scheme.requests.count, 1U);
    XCTAssertFalse(scheme.requests.firstObject.HTTPShouldHandleCookies);
    XCTAssertEqual(scheme.configurations.count, 1U);
    NSURLSessionConfiguration *configuration = scheme.configurations.firstObject;
    XCTAssertNil(configuration.identifier);
    XCTAssertNil(configuration.URLCache);
    XCTAssertNil(configuration.URLCredentialStorage);
    XCTAssertNil(configuration.HTTPCookieStorage);
    XCTAssertFalse(configuration.HTTPShouldSetCookies);
    XCTAssertEqual(configuration.requestCachePolicy, NSURLRequestReloadIgnoringLocalCacheData);
    XCTAssertEqual(configuration.timeoutIntervalForRequest, 30);
    XCTAssertEqual(configuration.timeoutIntervalForResource, 60);
}

- (void)testValidateResource_whenTransportFails_shouldPreserveDomainAndCodeWithoutSensitiveDiagnostics
{
    for (NSNumber *code in @[@(NSURLErrorTimedOut), @(NSURLErrorSecureConnectionFailed),
                             @(NSURLErrorNotConnectedToInternet), @(NSURLErrorCancelled)])
    {
        MSALTestAppDPoPFixtureScheme *scheme = [self preparedSchemeForBinding:NO];
        scheme.duplicateResponses = YES;
        NSString *sensitiveDetail = @"synthetic-sensitive-transport-detail";
        NSURL *failingURL = [NSURL URLWithString:@"https://example.invalid/api?sensitive=fixture"];
        NSError *failure = [NSError errorWithDomain:NSURLErrorDomain code:code.integerValue
                                          userInfo:@{NSLocalizedDescriptionKey: sensitiveDetail,
                                                     NSLocalizedFailureReasonErrorKey: sensitiveDetail,
                                                     NSLocalizedRecoverySuggestionErrorKey: sensitiveDetail,
                                                     NSURLErrorFailingURLErrorKey: failingURL,
                                                     NSURLErrorFailingURLStringErrorKey: failingURL.absoluteString,
                                                     NSUnderlyingErrorKey: [NSError errorWithDomain:NSOSStatusErrorDomain
                                                                                              code:errSecAuthFailed
                                                                                          userInfo:@{NSLocalizedDescriptionKey: sensitiveDetail}]}];
        MSIDTestURLResponse *response = [MSIDTestURLResponse new];
        [response setError:failure];
        scheme.responses = [@[response] mutableCopy];
        __block NSUInteger completions = 0;
        [scheme validateResourceWithCompletion:^(NSInteger status, NSError *error)
        {
            completions++;
            XCTAssertEqual(status, 0);
            XCTAssertNotNil(error);
            XCTAssertNotEqual(error, failure);
            XCTAssertEqualObjects(error.domain, failure.domain);
            XCTAssertEqual(error.code, failure.code);
            XCTAssertEqualObjects(error.userInfo, (@{NSLocalizedDescriptionKey: @"Resource transport failed."}));
        }];
        XCTAssertEqual(completions, 1U);
        XCTAssertEqual(scheme.sessions.count, 1U);
        MSALTestAppDPoPFixtureSession *session = scheme.sessions.firstObject;
        XCTAssertEqual(session.task.resumeCount, 1U);
        XCTAssertEqual(session.task.dispositionCount, 0U);
        XCTAssertNil(session.delegate);
        XCTAssertGreaterThan(session.invalidationCount, 0U);
    }
}

- (void)testResourceTransport_whenTaskCreationFails_shouldCompleteOnceAndInvalidateWithoutResuming
{
    MSALTestAppDPoPFixtureScheme *scheme = [self preparedSchemeForBinding:NO];
    scheme.failTaskCreation = YES;
    __block NSUInteger completions = 0;
    [scheme validateResourceWithCompletion:^(NSInteger status, NSError *error)
    {
        completions++;
        XCTAssertEqual(status, 0);
        XCTAssertEqualObjects(error.domain, MSIDErrorDomain);
        XCTAssertEqual(error.code, MSIDErrorServerInvalidResponse);
        XCTAssertEqualObjects(error.userInfo, (@{NSLocalizedDescriptionKey: @"Resource transport failed."}));
    }];
    XCTAssertEqual(completions, 1U);
    XCTAssertEqual(scheme.sessions.count, 1U);
    MSALTestAppDPoPFixtureSession *session = scheme.sessions.firstObject;
    XCTAssertEqual(session.taskCreationCount, 1U);
    XCTAssertNil(session.task);
    XCTAssertEqual(session.invalidationCount, 1U);
    XCTAssertNil(session.delegate);
    XCTAssertEqual(scheme.requests.count, 0U);
}

@end
