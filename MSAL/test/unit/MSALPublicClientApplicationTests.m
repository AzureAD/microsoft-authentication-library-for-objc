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
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.
//
//------------------------------------------------------------------------------

#import "MSALTestCase.h"
#import "XCTestCase+HelperMethods.h"
#import "MSALPublicClientApplication+Internal.h"
#import "MSIDTestSwizzle.h"
#import "MSIDTestBundle.h"
#import "MSALTestConstants.h"
#import "NSDictionary+MSIDTestUtil.h"
#import "MSIDKeychainTokenCache+MSIDTestsUtil.h"
#import "MSIDDefaultTokenCacheAccessor.h"
#import "MSIDAADV2TokenResponse.h"
#import "MSIDAccount.h"
#import "MSALAccount+Internal.h"
#import "MSIDAADOauth2Factory.h"
#import "MSIDAADV2IdTokenClaims.h"
#import "MSIDAccountIdentifier.h"
#import "NSURL+MSIDExtensions.h"
#import "MSIDAccountCredentialCache.h"
#import "MSALAccountId.h"
#import "MSIDAADV2Oauth2Factory.h"
#import "MSIDAADAuthority.h"
#import "NSString+MSALTestUtil.h"
#import "MSALAADAuthority.h"
#import "MSALAuthority_Internal.h"
#import "MSIDMacTokenCache.h"
#import "MSIDTestURLResponse.h"
#import "MSIDTestURLSession.h"
#import "MSIDDeviceId.h"
#import "NSString+MSIDTestUtil.h"
#import "MSIDAADNetworkConfiguration.h"
#import "MSIDLocalInteractiveController.h"
#import "MSIDInteractiveTokenRequestParameters.h"
#import "MSALTelemetryApiId.h"
#import "MSIDSilentController.h"
#import "MSIDRedirectUri.h"
#import "MSIDAppMetadataCacheItem.h"
#import "MSIDTestURLResponse+Util.h"
#import "MSALTenantProfile.h"
#import "MSALSliceConfig.h"
#import "MSALCacheConfig.h"
#import "MSALB2CAuthority.h"
#import "MSALAccountId+Internal.h"
#import "MSALCacheConfig.h"
#import "MSALAccountEnumerationParameters.h"
#import "MSALAccount+Internal.h"
#import "MSIDLegacyTokenCacheAccessor.h"
#import "MSIDAccountMetadataCacheAccessor.h"
#import "MSIDTestCacheDataSource.h"
#import "MSALOauth2ProviderFactory.h"
#import "MSALInteractiveTokenParameters.h"
#import "MSALWebviewParameters.h"
#import "MSALSilentTokenParameters.h"
#import "MSALSignoutParameters.h"
#import "MSIDSignoutController.h"
#import "MSIDSSOExtensionGetAccountsRequest.h"
#import "MSALPublicClientApplication+SingleAccount.h"
#import "MSALDeviceInfoProvider.h"
#import "MSALDeviceInformation+Internal.h"
#import "MSALWPJMetaData+Internal.h"
#import "MSIDDeviceInfo.h"
#import "MSALTestCacheTokenResponse.h"
#import "MSALAuthenticationSchemeBearer.h"
#import "MSALAuthenticationSchemePop.h"
#import "MSALAuthenticationSchemeProtocolInternal.h"
#import "MSALWipeCacheForAllAccountsConfig.h"
#import "MSIDWorkPlaceJoinConstants.h"
#import "MSIDWorkPlaceJoinUtilBase.h"
#import "MSIDWorkPlaceJoinUtil.h"
#import "MSIDBartFeatureUtil.h"
#import "MSALDeviceTokenParameters.h"
#import "MSALDeviceTokenResult.h"
#import "MSALDeviceTokenResult+Internal.h"
#import "MSIDTokenResult.h"
#import "MSIDFlightManager.h"
#import "MSIDRequestControlling.h"
#import "MSIDRequestParameters.h"
#import "MSALGlobalConfig.h"
#import "MSALResult.h"
#import "MSIDConfiguration.h"
#import "MSIDTestIdentifiers.h"
#import "MSIDTestIdTokenUtil.h"
#import "MSIDTestTokenResponse.h"

#if TARGET_OS_IPHONE
#import "MSIDApplicationTestUtil.h"
#else
#import "MSALAccountsProvider.h"
#import "MSIDMacACLKeychainAccessor.h"
#endif

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

@interface MSALFakeInteractiveRequest : NSObject

@property (atomic) NSString *state;
@property (atomic) MSIDRequestParameters *parameters;

@end

@implementation MSALFakeInteractiveRequest

@end

@interface MSALPublicClientApplicationTests : MSALTestCase

@property (nonatomic) MSIDDefaultTokenCacheAccessor *tokenCacheAccessor;
@property (nonatomic) MSIDAccountMetadataCacheAccessor *accountMetadataCache;

@end

@implementation MSALPublicClientApplicationTests

- (void)setUp
{
    [super setUp];
    
#if TARGET_OS_IPHONE
    id<MSIDExtendedTokenCacheDataSource> dataSource = MSIDKeychainTokenCache.defaultKeychainCache;
    self.tokenCacheAccessor = [[MSIDDefaultTokenCacheAccessor alloc] initWithDataSource:dataSource otherCacheAccessors:nil];
    self.accountMetadataCache = [[MSIDAccountMetadataCacheAccessor alloc] initWithDataSource:dataSource];
#else
    self.tokenCacheAccessor = [[MSIDDefaultTokenCacheAccessor alloc] initWithDataSource:[MSIDTestCacheDataSource new] otherCacheAccessors:nil];
    self.accountMetadataCache = [[MSIDAccountMetadataCacheAccessor alloc] initWithDataSource:[MSIDTestCacheDataSource new]];
#endif
    
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[UNIT_TEST_DEFAULT_REDIRECT_SCHEME] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    [self.tokenCacheAccessor clearWithContext:nil error:nil];
}

- (void)tearDown
{
#if TARGET_OS_IPHONE
    [[MSIDBartFeatureUtil sharedInstance] setBartSupportInAppCache:NO];
#endif
    MSALGlobalConfig.shouldRequestBoundAppRefreshTokens = NO;
    [super tearDown];
}

#pragma mark - Init

- (void)testInitWithClientId_whenClientIdIsNil_shouldReturnError
{
    NSError *error = nil;
    
    NSString *clientId = nil;
    
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId
                                                                              error:&error];
    
    XCTAssertNil(application);
    XCTAssertNotNil(error);
    XCTAssertEqual(error.code, MSALErrorInternal);
    NSInteger internalErrorCode = [error.userInfo[MSALInternalErrorCodeKey] integerValue];
    XCTAssertEqual(internalErrorCode, MSALInternalErrorInvalidParameter);
    XCTAssertNotNil(error.userInfo);
    XCTAssertNotNil(error.userInfo[MSALErrorDescriptionKey]);
    XCTAssertTrue([error.userInfo[MSALErrorDescriptionKey] containsString:@"clientId"]);
    XCTAssertEqualObjects(error.domain, MSALErrorDomain);
}

- (void)testInitWithClientId_whenClientIdIsNotNil_shouldInit
{
    NSError *error = nil;
    
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                              error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    XCTAssertEqualObjects(application.configuration.clientId, UNIT_TEST_CLIENT_ID);
    XCTAssertEqualObjects(application.configuration.redirectUri, nil);
#if TARGET_OS_IPHONE
    XCTAssertEqualObjects(application.configuration.cacheConfig.keychainSharingGroup, @"com.microsoft.adalcache");
#endif
    
    XCTAssertEqualObjects(MSIDAADNetworkConfiguration.defaultConfiguration.aadApiVersion, @"v2.0");
}

- (void)testInitWithConfigurationAndAuthorityAndRedirectUri_whenNilRedirectUriAndValidClientIdAndAuthority_shouldReturnApplicationAndNilError
{
    MSALAuthority *authority = [@"https://login.microsoftonline.com/contoso.com" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    
    NSError *error = nil;
    
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    XCTAssertEqualObjects(application.configuration.clientId, UNIT_TEST_CLIENT_ID);
    XCTAssertEqualObjects(application.configuration.authority, authority);
    XCTAssertEqualObjects(application.configuration.redirectUri, nil);
    
#if TARGET_OS_IPHONE
    XCTAssertEqualObjects(application.configuration.cacheConfig.keychainSharingGroup, @"com.microsoft.adalcache");
#endif
}

- (void)test_non_nil_sdkVersion
{
    XCTSkip("Skip this test for private preview versioning");
    NSString *versionFromInfo = [[NSBundle bundleForClass:MSALPublicClientApplication.class] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSString *version = [MSALPublicClientApplication sdkVersion];
    XCTAssertNotNil(version);
    XCTAssertEqualObjects(version, versionFromInfo);
}

- (void)testInitWithConfigurationAndAuthorityAndRedirectUri_whenValidClientIdAndAuthorityAndRedirectUri_shouldReturnApplicationAndNilError
{
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[@"msauth.mycustom.redirect"] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"mycustom.redirect://bundle_id"];
    
    MSALAuthority *authority = [@"https://login.microsoftonline.com/contoso.com" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:@"msauth.mycustom.redirect://bundle_id://auth"
                                                                                                  authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    XCTAssertEqualObjects(application.configuration.clientId, UNIT_TEST_CLIENT_ID);
    XCTAssertEqualObjects(application.configuration.authority, authority);
    XCTAssertEqualObjects(application.configuration.redirectUri, @"msauth.mycustom.redirect://bundle_id://auth");
#if TARGET_OS_IPHONE
    XCTAssertEqualObjects(application.configuration.cacheConfig.keychainSharingGroup, @"com.microsoft.adalcache");
#endif
}

- (void)testInitWithConfigurationAndAuthorityAndRedirectUri_whenNilRedirectUriAndByPassValidation_shouldReturnApplicationAndNilError
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:@"client_id"
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    config.knownAuthorities = @[authority];
    config.bypassRedirectURIValidation = true;
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
}

- (void)testInitWithConfigurationAndAuthorityAndRedirectUri_whenCustomRedirectUri_withUnsupportedSchemeAndAADAuthority_shouldReturnError
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    NSArray *urlTypes = @[@{@"CFBundleURLSchemes": @[@"unsupportedScheme"]}];
    [MSIDTestBundle overrideObject:urlTypes forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"test.bundle.identifier"];
    
    NSString *redirectUri = @"unsupportedScheme://auth";
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:@"client_id"
                                                                                                redirectUri:redirectUri
                                                                                                  authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNil(application);
    XCTAssertNotNil(error);
    XCTAssertEqualObjects(error.domain, MSALErrorDomain);
    XCTAssertNotNil(error.userInfo[MSALErrorDescriptionKey]);
    XCTAssertEqual(error.code, MSALErrorInternal);
    XCTAssertEqualObjects(error.userInfo[MSALInternalErrorCodeKey], @(MSALInternalErrorInvalidRedirectURI));
}


- (void)testInitWithConfigurationAndAuthorityAndRedirectUri_whenCustomRedirectUri_withHttpsSchemeAndAADAuthority_shouldReturnError
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    NSArray *urlTypes = @[@{@"CFBundleURLSchemes": @[@"myapp"]}];
    [MSIDTestBundle overrideObject:urlTypes forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"test.bundle.identifier"];
    
    NSString *redirectUri = @"https://example.com";
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:@"client_id"
                                                                                                redirectUri:redirectUri
                                                                                                  authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNil(application);
    XCTAssertNotNil(error);
    XCTAssertEqualObjects(error.domain, MSALErrorDomain);
    XCTAssertNotNil(error.userInfo[MSALErrorDescriptionKey]);
    XCTAssertEqual(error.code, MSALErrorInternal);
    XCTAssertEqualObjects(error.userInfo[MSALInternalErrorCodeKey], @(MSALInternalErrorInvalidRedirectURI));
}

- (void)testInitWithConfigurationAndAuthorityAndRedirectUri_whenCustomRedirectUri_withMissingHostAndAADAuthority_shouldReturnError
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    NSArray *urlTypes = @[@{@"CFBundleURLSchemes": @[@"myapp"]}];
    [MSIDTestBundle overrideObject:urlTypes forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"test.bundle.identifier"];
    
    NSString *redirectUri = @"myapp://";
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:@"client_id"
                                                                                                redirectUri:redirectUri
                                                                                                  authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNil(application);
    XCTAssertNotNil(error);
    XCTAssertEqualObjects(error.domain, MSALErrorDomain);
    XCTAssertNotNil(error.userInfo[MSALErrorDescriptionKey]);
    XCTAssertEqual(error.code, MSALErrorInternal);
    XCTAssertEqualObjects(error.userInfo[MSALInternalErrorCodeKey], @(MSALInternalErrorInvalidRedirectURI));
}

- (void)testInitWithConfigurationAndAuthorityAndRedirectUri_whenCustomRedirectUri_withMissingHostAndNonAADAuthority_shouldReturnApplicationAndNilError
{
    __auto_type authority = [@"https://login.microsoftonline.com/consumers" msalAuthority];
    
    NSArray *urlTypes = @[@{@"CFBundleURLSchemes": @[@"myapp"]}];
    [MSIDTestBundle overrideObject:urlTypes forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"test.bundle.identifier"];
    
    NSString *redirectUri = @"myapp://";
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:@"client_id"
                                                                                                redirectUri:redirectUri
                                                                                                  authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssert(application);
    XCTAssertNil(error);
}

- (void)testInitWithConfigurationAndAuthorityAndRedirectUri_whenCustomRedirectUri_withMissingHostAndConsumerAuthority_shouldReturnApplicationAndNilError
{
    NSURL *authorityURL = [NSURL URLWithString:@"https://myb2c.authority.com/mypath/mypath2/mypolicy/mypolicy2?policyId=queryParam"];
    MSALB2CAuthority *b2cAuthority = [[MSALB2CAuthority alloc] initWithURL:authorityURL error:nil];
    
    NSArray *urlTypes = @[@{@"CFBundleURLSchemes": @[@"myapp"]}];
    [MSIDTestBundle overrideObject:urlTypes forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"test.bundle.identifier"];
    
    NSString *redirectUri = @"myapp://";
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:@"client_id"
                                                                                                redirectUri:redirectUri
                                                                                                  authority:b2cAuthority];
    config.knownAuthorities = @[b2cAuthority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssert(application);
    XCTAssertNil(error);
}

#if TARGET_OS_IPHONE

- (void)testInitWithClientId_whenSchemeNotRegistered_shouldReturnNilApplicationAndFillError
{
    // By default the initializer for MSALPublicClientApplication should fail due to the redirect URI
    // not being listed in the info plist
    NSArray* override = @[ @{ @"CFBundleURLSchemes" : @[] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    NSError *error = nil;
    
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                              error:&error];
    
    XCTAssertNil(application);
    XCTAssertNotNil(error);
    XCTAssertEqual(error.code, MSALErrorInternal);
    NSInteger internalErrorCode = [error.userInfo[MSALInternalErrorCodeKey] integerValue];
    XCTAssertEqual(internalErrorCode, MSALInternalErrorRedirectSchemeNotRegistered);
    XCTAssertEqualObjects(error.domain, MSALErrorDomain);
}

- (void)testInitWithClientId_whenBrokerQuerySchemeIsNotRegistered_shouldReturnNilApplicationAndFillError
{
    NSArray *schemes = @[@"msauthv2", @"msauthv-wrong"];
    [MSIDTestBundle overrideObject:schemes forKey:@"LSApplicationQueriesSchemes"];
    
    NSArray *urlTypes = @[@{@"CFBundleURLSchemes": @[@"msauth.test.bundle.identifier"]}];
    [MSIDTestBundle overrideObject:urlTypes forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"test.bundle.identifier"];
    
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityAuto;
    
    NSError *error;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                              error:&error];
    
    XCTAssertNil(application);
    XCTAssertNotNil(error);
    XCTAssertEqual(error.code, MSALErrorInternal);
    NSInteger internalErrorCode = [error.userInfo[MSALInternalErrorCodeKey] integerValue];
    XCTAssertEqual(internalErrorCode, MSALInternalErrorRedirectSchemeNotRegistered);
    XCTAssertEqualObjects(error.domain, MSALErrorDomain);
}

- (void)testInitWithConfigurationAndAuthorityAndRedirectUri_whenInvalidSchemeRegistered_shouldReturnNilApplicationAndFillError
{
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[@"mycustom.redirect"] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    MSALAuthority *authority = [@"https://login.microsoftonline.com/contoso.com" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:@"mycustom.wrong.redirect://bundle_id"
                                                                                                  authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNil(application);
    XCTAssertNotNil(error);
}

- (void)testInitWithClientIdAndKeychainGroup_whenAllValidParameters_shouldReturnApplicationAndNilError
{
    NSError *error = nil;
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID];
    config.cacheConfig.keychainSharingGroup = @"com.contoso.msalcache";
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    XCTAssertEqualObjects(application.configuration.clientId, UNIT_TEST_CLIENT_ID);
    XCTAssertEqualObjects(application.configuration.redirectUri, nil);
    XCTAssertEqualObjects(application.configuration.cacheConfig.keychainSharingGroup, @"com.contoso.msalcache");
}

- (void)testInitWithClientIdAndAuthorityAndKeychainGroup_whenAllValidParameters_shouldReturnApplicationAndNilError
{
    MSALAuthority *authority = [@"https://login.microsoftonline.com/contoso.com" msalAuthority];
    NSError *error = nil;
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:authority];
    config.cacheConfig.keychainSharingGroup = @"com.contoso.msalcache";
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    XCTAssertEqualObjects(application.configuration.clientId, UNIT_TEST_CLIENT_ID);
    XCTAssertEqualObjects(application.configuration.authority, authority);
    XCTAssertEqualObjects(application.configuration.redirectUri, nil);
    XCTAssertEqualObjects(application.configuration.cacheConfig.keychainSharingGroup, @"com.contoso.msalcache");
}

- (void)testInitWithClientIdAndAuthorityAndRedirectUriAndKeychainGroup_whenAllValidParameters_shouldReturnApplicationAndNilError
{
    MSALAuthority *authority = [@"https://login.microsoftonline.com/contoso.com" msalAuthority];
    NSError *error = nil;
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:UNIT_TEST_DEFAULT_REDIRECT_URI authority:authority];
    config.cacheConfig.keychainSharingGroup = @"com.contoso.msalcache";
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    XCTAssertEqualObjects(application.configuration.clientId, UNIT_TEST_CLIENT_ID);
    XCTAssertEqualObjects(application.configuration.authority, authority);
    XCTAssertEqualObjects(application.configuration.redirectUri, UNIT_TEST_DEFAULT_REDIRECT_URI);
    XCTAssertEqualObjects(application.configuration.cacheConfig.keychainSharingGroup, @"com.contoso.msalcache");
}

- (void)testInitWithClientId_whenKeychainGroupNotSpecified_shouldHaveDefaultKeychainGroup
{
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[UNIT_TEST_DEFAULT_REDIRECT_SCHEME] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    
    MSALPublicClientApplication *app = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    XCTAssertEqualObjects(app.configuration.cacheConfig.keychainSharingGroup, MSIDKeychainTokenCache.defaultKeychainGroup);
}

- (void)testInitWithConfigurationAndAuthorityAndRedirectUri_whenNilRedirectUriAndKeychainGroupNotSpecified_shouldHaveDefaultKeychainGroup
{
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[UNIT_TEST_DEFAULT_REDIRECT_SCHEME] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    
    MSALAuthority *authority = [@"https://login.microsoftonline.com/contoso.com" msalAuthority];
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    MSALPublicClientApplication *app = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:nil];
    XCTAssertEqualObjects(app.configuration.cacheConfig.keychainSharingGroup, MSIDKeychainTokenCache.defaultKeychainGroup);
}

- (void)testInitWithConfigurationAndAuthorityAndRedirectUri_whenKeychainGroupNotSpecified_shouldHaveDefaultKeychainGroup
{
    MSALAuthority *authority = [@"https://login.microsoftonline.com/contoso.com" msalAuthority];
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:UNIT_TEST_DEFAULT_REDIRECT_URI
                                                                                                  authority:authority];
    MSALPublicClientApplication *app = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:nil];
    XCTAssertEqualObjects(app.configuration.cacheConfig.keychainSharingGroup, MSIDKeychainTokenCache.defaultKeychainGroup);
}

- (void)testInitWithClientIdAndAuthorityAndRedirectUriAndKeychainGroup_whenKeychainGroupSpecifiedNil_shouldHaveKeychainGroupDefault
{
    MSALAuthority *authority = [@"https://login.microsoftonline.com/contoso.com" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:UNIT_TEST_DEFAULT_REDIRECT_URI authority:authority];
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:nil];
    
    XCTAssertEqualObjects(application.configuration.cacheConfig.keychainSharingGroup, @"com.microsoft.adalcache");
}

- (void)testInitWithClientIdAndAuthorityAndRedirectUriAndKeychainGroup_whenKeychainGroupCustomSpecified_shouldHaveCustomKeychainGroup
{
    MSALAuthority *authority = [@"https://login.microsoftonline.com/contoso.com" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:UNIT_TEST_DEFAULT_REDIRECT_URI authority:authority];
    config.cacheConfig.keychainSharingGroup = @"com.contoso.msalcache";
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:nil];
    
    XCTAssertEqualObjects(application.configuration.cacheConfig.keychainSharingGroup, @"com.contoso.msalcache");
}
#endif

#pragma mark - acquireToken

- (void)testAcquireTokenScopes
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    __block dispatch_semaphore_t dsem = dispatch_semaphore_create(0);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         MSIDInteractiveTokenRequestParameters *params = [obj interactiveRequestParamaters];
         XCTAssertNotNil(params);
         
         NSString *expectedTelemetryAPIId = [NSString stringWithFormat:@"%ld", (long)MSALTelemetryApiIdAcquireWithTokenParameters];
         XCTAssertEqualObjects(params.telemetryApiId, expectedTelemetryAPIId);
         XCTAssertEqualObjects(params.authority, [@"https://login.microsoftonline.com/common" msalAuthority].msidAuthority);
         XCTAssertEqualObjects(params.target, @"fakescope");
         XCTAssertEqualObjects(params.oidcScope, @"openid profile offline_access");
         XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
         XCTAssertEqualObjects(params.redirectUri, UNIT_TEST_DEFAULT_REDIRECT_URI);
         XCTAssertEqualObjects(params.extraURLQueryParameters, (@{ @"slice" : @"slice", @"dc" : @"dc" }));
         XCTAssertTrue(params.extraAuthorizeURLQueryParameters.count == 0);
         XCTAssertNil(params.loginHint);
         XCTAssertEqualObjects(params.logComponent, @"MSAL");
         XCTAssertNotNil(params.correlationId);
         
         completionBlock(nil, nil);
     }];

    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
    
    MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope"]
                                                                                      webviewParameters:webParameters];
    
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        
        dispatch_semaphore_signal(dsem);
    }];
    
    dispatch_semaphore_wait(dsem, DISPATCH_TIME_NOW);
    application = nil;
}

- (void)testAcquireTokenScopes_WithNilParentViewController_shouldReturnError
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    __block dispatch_semaphore_t dsem = dispatch_semaphore_create(0);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         completionBlock(nil, nil);
     }];
    
    MSALViewController *parentViewController = nil;
    MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:parentViewController];
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope"]
                                                                                      webviewParameters:webParameters];
    
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        
        dispatch_semaphore_signal(dsem);
    }];
    
    dispatch_semaphore_wait(dsem, DISPATCH_TIME_NOW);
    application = nil;
}

- (void)testAcquireTokenScopes_WithInvalidParentViewController_shouldReturnError
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    __block dispatch_semaphore_t dsem = dispatch_semaphore_create(0);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         completionBlock(nil, nil);
     }];

    static dispatch_once_t once;
    static MSALViewController *controller;
    
#if TARGET_OS_IPHONE
    dispatch_once(&once, ^{
        controller = [UIViewController new];
    });
#else
    dispatch_once(&once, ^{
        controller = [NSViewController new];
    });
#endif

    MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:controller];
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope"]
                                                                                      webviewParameters:webParameters];
    
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        
        dispatch_semaphore_signal(dsem);
    }];
    
    dispatch_semaphore_wait(dsem, DISPATCH_TIME_NOW);
    application = nil;
}

- (void)testAcquireTokenScopes_WithNilWebviewParameters_shouldReturnError
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    __block dispatch_semaphore_t dsem = dispatch_semaphore_create(0);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         completionBlock(nil, nil);
     }];

    MSALWebviewParameters *webParameters = nil;
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope"]
                                                                                      webviewParameters:webParameters];
    
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        
        dispatch_semaphore_signal(dsem);
    }];
    
    dispatch_semaphore_wait(dsem, DISPATCH_TIME_NOW);
    application = nil;
}
#pragma mark - Known authorities

- (void)testAcquireToken_whenKnownAADAuthority_shouldNotForceValidation
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
        XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
        
        MSIDInteractiveTokenRequestParameters *params = [obj interactiveRequestParamaters];
        XCTAssertNotNil(params);
        
        XCTAssertFalse(params.validateAuthority);
        completionBlock(nil, nil);
    }];
    
#if TARGET_OS_IPHONE
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
#endif
    
    
    MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"]
                                                                                      webviewParameters:webParameters];
    parameters.loginHint = @"fakeuser@contoso.com";
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
    }];
}

- (void)testAcquireToken_whenKnownCustomAADAuthority_shouldNotForceValidation
{
    __auto_type authority = [@"https://login.custom.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         
         MSIDInteractiveTokenRequestParameters *params = [obj interactiveRequestParamaters];
         XCTAssertNotNil(params);
         
         XCTAssertFalse(params.validateAuthority);
         XCTAssertTrue(params.authority.isDeveloperKnown);
         completionBlock(nil, nil);
     }];
    
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
    
    MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"]
                                                                                      webviewParameters:webParameters];
    parameters.loginHint = @"fakeuser@contoso.com";
    
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
    }];
}

- (void)testAcquireToken_whenCustomCompletionBlockQueue_shouldExecuteOnThatQueue_BearerFlow
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         completionBlock(nil, nil);
     }];
    
    MSALInteractiveTokenParameters *params = nil;
    
#if TARGET_OS_IPHONE
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
#endif

    MSALWebviewParameters *webParams = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    params = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"]
                                                  webviewParameters:webParams];
    params.completionBlockQueue = dispatch_queue_create([@"test.queue" cStringUsingEncoding:NSASCIIStringEncoding], DISPATCH_QUEUE_CONCURRENT);
    const char *l1 = dispatch_queue_get_label(params.completionBlockQueue);
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Acquire token"];
    
    [application acquireTokenWithParameters:params
                            completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error) {
                                
                                const char *l2 = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
                                XCTAssertEqual(l1, l2);
                                [expectation fulfill];
                            }];
    
    [self waitForExpectationsWithTimeout:1.0 handler:nil];
}

- (void)testAcquireToken_whenCustomCompletionBlockQueue_shouldExecuteOnThatQueue_PopFlow
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
        XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
        completionBlock(nil, nil);
    }];
    
    MSALInteractiveTokenParameters *params = nil;
    
#if TARGET_OS_IPHONE
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
#endif
    
    MSALWebviewParameters *webParams = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    params = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"] webviewParameters:webParams];
    NSURL *requestUrl = [NSURL URLWithString:@"https://signedhttprequest.azurewebsites.net/api/validateSHR"];
    params.authenticationScheme = [[MSALAuthenticationSchemePop alloc] initWithHttpMethod:MSALHttpMethodPOST requestUrl:requestUrl nonce:nil additionalParameters:nil];

    params.completionBlockQueue = dispatch_queue_create([@"test.queue" cStringUsingEncoding:NSASCIIStringEncoding], DISPATCH_QUEUE_CONCURRENT);
    const char *l1 = dispatch_queue_get_label(params.completionBlockQueue);
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Acquire token"];
    
    [application acquireTokenWithParameters:params
                            completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error) {
        
        const char *l2 = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
        XCTAssertEqual(l1, l2);
        [expectation fulfill];
    }];
    
    [self waitForExpectationsWithTimeout:1.0 handler:nil];
}
#if TARGET_OS_IPHONE
- (void)testAcquireToken_whenCustomCompletionBlockQueueAndParentControllerNilError_shouldExecuteOnThatQueue
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         completionBlock(nil, nil);
     }];
    
    MSALInteractiveTokenParameters *params = nil;
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
    UIViewController *controller = nil;
    MSALWebviewParameters *webParams = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:controller];
    params = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"] webviewParameters:webParams];
    params.completionBlockQueue = dispatch_queue_create([@"test.queue" cStringUsingEncoding:NSASCIIStringEncoding], DISPATCH_QUEUE_CONCURRENT);
    const char *l1 = dispatch_queue_get_label(params.completionBlockQueue);
    
    [application acquireTokenWithParameters:params
                            completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error) {
                                
                                const char *l2 = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
                                XCTAssertEqual(l1, l2);
                            }];
}

- (void)testAcquireToken_whenCustomCompletionBlockQueueAndWindowNilError_shouldExecuteOnThatQueue
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         completionBlock(nil, nil);
     }];
    
    MSALInteractiveTokenParameters *params = nil;
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;

    static dispatch_once_t once;
    static UIViewController *controller;
    
    dispatch_once(&once, ^{
        controller = [UIViewController new];
    });
    
    MSALWebviewParameters *webParams = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:controller];
    params = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"] webviewParameters:webParams];
    controller.view = nil;
    params.completionBlockQueue = dispatch_queue_create([@"test.queue" cStringUsingEncoding:NSASCIIStringEncoding], DISPATCH_QUEUE_CONCURRENT);
    const char *l1 = dispatch_queue_get_label(params.completionBlockQueue);
    
    [application acquireTokenWithParameters:params
                            completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error) {
                                
                                const char *l2 = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
                                XCTAssertEqual(l1, l2);
                            }];
}
#endif

- (void)testAcquireToken_whenCustomCompletionBlockQueueAndScopeIsReservedError_shouldExecuteOnThatQueue
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         completionBlock(nil, nil);
     }];
    
    MSALInteractiveTokenParameters *params = nil;
#if TARGET_OS_IPHONE
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
#endif
    MSALWebviewParameters *webParams = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    params = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"profile"] webviewParameters:webParams];
    params.completionBlockQueue = dispatch_queue_create([@"test.queue" cStringUsingEncoding:NSASCIIStringEncoding], DISPATCH_QUEUE_CONCURRENT);
    const char *l1 = dispatch_queue_get_label(params.completionBlockQueue);
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Acquire token"];
    
    [application acquireTokenWithParameters:params
                            completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error) {
                                
                                const char *l2 = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
                                XCTAssertEqual(l1, l2);
                                [expectation fulfill];
                            }];
    
    [self waitForExpectationsWithTimeout:1.0 handler:nil];
}

- (void)testAcquireTokenSilent_whenCustomCompletionBlockQueue_shouldExecuteOnThatQueue_BearerFlow
{
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:[@"https://login.microsoftonline.com/common" msalAuthority]];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDSilentController class]
                              block:(id)^(MSIDSilentController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDSilentController class]]);
         completionBlock(nil, nil);
     }];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"username"
                                                   homeAccountId:[[MSALAccountId alloc] initWithAccountIdentifier:@"kk" objectId:@"oid" tenantId:@"tid"]
                                                     environment:@"env"
                                                  tenantProfiles:nil];
    
    MSALSilentTokenParameters *params = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"] account:account];
    
    params.completionBlockQueue = dispatch_queue_create([@"test.queue" cStringUsingEncoding:NSASCIIStringEncoding], DISPATCH_QUEUE_CONCURRENT);
    const char *l1 = dispatch_queue_get_label(params.completionBlockQueue);
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Acquire token"];
    
    [application acquireTokenSilentWithParameters:params
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error) {
                                      const char *l2 = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
                                      XCTAssertEqual(l1, l2);
                                      [expectation fulfill];
    }];
    
    [self waitForExpectationsWithTimeout:1.0 handler:nil];
}

- (void)testAcquireTokenSilent_whenCustomCompletionBlockQueue_shouldExecuteOnThatQueue_PopFlow
{
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:[@"https://login.microsoftonline.com/common" msalAuthority]];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDSilentController class]
                              block:(id)^(MSIDSilentController *obj, MSIDRequestCompletionBlock completionBlock)
     {
        XCTAssertTrue([obj isKindOfClass:[MSIDSilentController class]]);
        completionBlock(nil, nil);
    }];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"username"
                                                   homeAccountId:[[MSALAccountId alloc] initWithAccountIdentifier:@"kk" objectId:@"oid" tenantId:@"tid"]
                                                     environment:@"env"
                                                  tenantProfiles:nil];
    
    MSALSilentTokenParameters *params = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"] account:account];
    NSURL *requestUrl = [NSURL URLWithString:@"https://signedhttprequest.azurewebsites.net/api/validateSHR"];
    params.authenticationScheme = [[MSALAuthenticationSchemePop alloc] initWithHttpMethod:MSALHttpMethodPOST requestUrl:requestUrl nonce:nil additionalParameters:nil];

    params.completionBlockQueue = dispatch_queue_create([@"test.queue" cStringUsingEncoding:NSASCIIStringEncoding], DISPATCH_QUEUE_CONCURRENT);
    const char *l1 = dispatch_queue_get_label(params.completionBlockQueue);
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Acquire token"];
    
    [application acquireTokenSilentWithParameters:params
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error) {
        const char *l2 = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
        XCTAssertEqual(l1, l2);
        [expectation fulfill];
    }];
    
    [self waitForExpectationsWithTimeout:1.0 handler:nil];
}

- (void)testAcquireTokenSilent_whenCustomCompletionBlockQueueAndScopeIsReservedError_shouldExecuteOnThatQueue
{
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:[@"https://login.microsoftonline.com/common" msalAuthority]];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDSilentController class]
                              block:(id)^(MSIDSilentController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDSilentController class]]);
         completionBlock(nil, nil);
     }];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"username"
                                                   homeAccountId:[[MSALAccountId alloc] initWithAccountIdentifier:@"kk" objectId:@"oid" tenantId:@"tid"]
                                                     environment:@"env"
                                                  tenantProfiles:nil];
    
    MSALSilentTokenParameters *params = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"profile"] account:account];
    
    params.completionBlockQueue = dispatch_queue_create([@"test.queue" cStringUsingEncoding:NSASCIIStringEncoding], DISPATCH_QUEUE_CONCURRENT);
    const char *l1 = dispatch_queue_get_label(params.completionBlockQueue);
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Acquire token"];
    
    [application acquireTokenSilentWithParameters:params
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error) {
                                      const char *l2 = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
                                      XCTAssertEqual(l1, l2);
                                      [expectation fulfill];
    }];
    
    [self waitForExpectationsWithTimeout:1.0 handler:nil];
}

- (void)testAcquireToken_whenNoCustomCompletionBlockQueue_andInvokedFromBackgroundQueue_shouldExecuteOnMainQueue
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:authority];
    config.knownAuthorities = @[authority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         completionBlock(nil, nil);
     }];
    
    MSALInteractiveTokenParameters *params = nil;
    
#if TARGET_OS_IPHONE
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
    UIViewController *controller = nil;
#else
    NSViewController *controller = nil;
#endif
    
    MSALWebviewParameters *webParams = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:controller];
    params = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"] webviewParameters:webParams];
    XCTestExpectation *expectation = [self expectationWithDescription:@"Acquire token"];
    
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        [application acquireTokenWithParameters:params
                                completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error) {
                                    
                                    XCTAssertTrue([NSThread isMainThread]);
                                    [expectation fulfill];
                                }];
    });
    
    [self waitForExpectationsWithTimeout:1.0 handler:nil];
}

- (void)testAcquireToken_whenKnownB2CAuthority_shouldNotValidate_BearerFlow
{
    NSURL *authorityURL = [NSURL URLWithString:@"https://myb2c.authority.com/mypath/mypath2/mypolicy/mypolicy2?policyId=queryParam"];
    MSALB2CAuthority *b2cAuthority = [[MSALB2CAuthority alloc] initWithURL:authorityURL error:nil];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:b2cAuthority];
    config.knownAuthorities = @[b2cAuthority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         
         MSIDInteractiveTokenRequestParameters *params = [obj interactiveRequestParamaters];
         XCTAssertNotNil(params);
         
         XCTAssertFalse(params.validateAuthority);
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://myb2c.authority.com/mypath/mypath2/mypolicy/mypolicy2");
         completionBlock(nil, nil);
     }];
    
#if TARGET_OS_IPHONE
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
#endif
    
    MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"]
                                                                                      webviewParameters:webParameters];
    parameters.loginHint = @"fakeuser@contoso.com";
    
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
    }];
}

- (void)testAcquireToken_whenKnownB2CAuthority_shouldNotValidate_PopFlow
{
    NSURL *authorityURL = [NSURL URLWithString:@"https://myb2c.authority.com/mypath/mypath2/mypolicy/mypolicy2?policyId=queryParam"];
    MSALB2CAuthority *b2cAuthority = [[MSALB2CAuthority alloc] initWithURL:authorityURL error:nil];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:b2cAuthority];
    config.knownAuthorities = @[b2cAuthority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
        XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
        
        MSIDInteractiveTokenRequestParameters *params = [obj interactiveRequestParamaters];
        
        XCTAssertNotNil(params);
        
        XCTAssertFalse(params.validateAuthority);
        XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://myb2c.authority.com/mypath/mypath2/mypolicy/mypolicy2");
        completionBlock(nil, nil);
    }];
    
#if TARGET_OS_IPHONE
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
#endif
    
    MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"]
                                                                                      webviewParameters:webParameters];
    parameters.loginHint = @"fakeuser@contoso.com";
    
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
    }];
}

- (void)testAcquireTokenSilent_whenKnownB2CAuthority_shouldNotValidate
{
    NSURL *authorityURL = [NSURL URLWithString:@"https://contoso.b2clogin.com/tfp/contoso.onmicrosoft.com/B2C_1_signup-signin"];
    MSALB2CAuthority *b2cAuthority = [[MSALB2CAuthority alloc] initWithURL:authorityURL error:nil];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:b2cAuthority];
    config.knownAuthorities = @[b2cAuthority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
#if TARGET_OS_IPHONE
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
#endif
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDSilentController class]
                              block:(id)^(MSIDSilentController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDSilentController class]]);
         
         MSIDRequestParameters *params = [obj requestParameters];
         XCTAssertNotNil(params);
         
         XCTAssertFalse(params.validateAuthority);
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://contoso.b2clogin.com/tfp/contoso.onmicrosoft.com/B2C_1_signup-signin");
         completionBlock(nil, nil);
     }];
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"uid.utid" objectId:@"uid" tenantId:@"utid"];
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:nil homeAccountId:accountId environment:@"myb2c.authority.com" tenantProfiles:nil];
    
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"]
                                                                                      account:account];
    
    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error) {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
    }];
}

- (void)testAcquireTokenSilent_whenNoTfpAuthority_shouldNotValidate
{
    NSURL *authorityURL = [NSURL URLWithString:@"https://contoso.b2clogin.com/contoso.onmicrosoft.com/nontfp_path/B2C_1_signup-signin"];
    MSALB2CAuthority *b2cAuthority = [[MSALB2CAuthority alloc] initWithURL:authorityURL error:nil];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID redirectUri:nil authority:b2cAuthority];
    config.knownAuthorities = @[b2cAuthority];
    
    NSError *error = nil;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
#if TARGET_OS_IPHONE
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
#endif
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDSilentController class]
                              block:(id)^(MSIDSilentController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDSilentController class]]);
         
         MSIDRequestParameters *params = [obj requestParameters];
         XCTAssertNotNil(params);
         
         XCTAssertFalse(params.validateAuthority);
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://contoso.b2clogin.com/contoso.onmicrosoft.com/nontfp_path/B2C_1_signup-signin");
         completionBlock(nil, nil);
     }];
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"uid.utid" objectId:@"uid" tenantId:@"utid"];
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:nil homeAccountId:accountId environment:@"myb2c.authority.com" tenantProfiles:nil];
    
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"]
                                                                                      account:account];
    
    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error) {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
    }];
}

#pragma mark - acquireToken using Login Hint

- (void)testAcquireScopesLoginHint
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         
         MSIDInteractiveTokenRequestParameters *params = [obj interactiveRequestParamaters];
         XCTAssertNotNil(params);
         
         NSString *expectedApiId = [NSString stringWithFormat:@"%ld", (long)MSALTelemetryApiIdAcquireWithTokenParameters];
         XCTAssertEqualObjects(params.telemetryApiId, expectedApiId);
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://login.microsoftonline.com/common");
         XCTAssertEqualObjects(params.target, @"fakescope1 fakescope2");
         XCTAssertEqualObjects(params.oidcScope, @"openid profile offline_access");
         XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
         XCTAssertEqualObjects(params.redirectUri, UNIT_TEST_DEFAULT_REDIRECT_URI);
         XCTAssertEqualObjects(params.extraURLQueryParameters, (@{ @"slice" : @"slice", @"dc" : @"dc" }));;
         XCTAssertNotNil(params.correlationId);
         XCTAssertNil(params.extraScopesToConsent);
         XCTAssertEqual(params.promptType, MSIDPromptTypePromptIfNecessary);
         XCTAssertTrue(params.extraAuthorizeURLQueryParameters.count == 0);
         XCTAssertEqualObjects(params.loginHint, @"fakeuser@contoso.com");
         
         completionBlock(nil, nil);
     }];
    
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
    
    MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"]
                                                                                      webviewParameters:webParameters];
    parameters.loginHint = @"fakeuser@contoso.com";
    
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
    }];
}


- (void)testAcquireScopesLoginHintBehaviorEQPs_andCustomKeychainGroup
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    config.cacheConfig.keychainSharingGroup = @"com.mycustom.group";
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         
         MSIDInteractiveTokenRequestParameters *params = [obj interactiveRequestParamaters];
         XCTAssertNotNil(params);
         
         NSString *expectedApiId = [NSString stringWithFormat:@"%ld", (long)MSALTelemetryApiIdAcquireWithTokenParameters];
         XCTAssertEqualObjects(params.telemetryApiId, expectedApiId);
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://login.microsoftonline.com/common");
         XCTAssertEqualObjects(params.target, @"fakescope1 fakescope2");
         XCTAssertEqualObjects(params.oidcScope, @"openid profile offline_access");
         XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
         XCTAssertEqualObjects(params.redirectUri, UNIT_TEST_DEFAULT_REDIRECT_URI);
         XCTAssertEqualObjects(params.extraURLQueryParameters, (@{ @"slice" : @"slice", @"dc" : @"dc", @"eqp1" : @"val1", @"eqp2" : @"val2" }));
         XCTAssertNotNil(params.correlationId);
         XCTAssertEqualObjects(params.extraAuthorizeURLQueryParameters, (@{}));
         XCTAssertEqualObjects(params.loginHint, @"fakeuser@contoso.com");
         XCTAssertNil(params.extraScopesToConsent);
         XCTAssertEqual(params.promptType, MSIDPromptTypeLogin);
         XCTAssertEqualObjects(params.keychainAccessGroup, @"com.mycustom.group");
         
         completionBlock(nil, nil);
     }];
    
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
#if TARGET_OS_IPHONE
    UIViewController *parentController = nil;
#else
    NSViewController *parentController = nil;
#endif
    
    MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:parentController];
    webParameters.webviewType = MSALWebviewTypeWKWebView;
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"]
                                                                                      webviewParameters:webParameters];
    
    parameters.promptType = MSALPromptTypeLogin;
    parameters.loginHint = @"fakeuser@contoso.com";
    parameters.extraQueryParameters = @{ @"eqp1" : @"val1", @"eqp2" : @"val2" };
    
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
         XCTAssertNil(result);
         XCTAssertNotNil(error);
     }];
}

- (void)testAcquireScopesAddlScopesLoginHintuiBehaviorEQPAuthorityCorrelationId
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    __block NSUUID *correlationId = [NSUUID new];
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         
         MSIDInteractiveTokenRequestParameters *params = [obj interactiveRequestParamaters];
         XCTAssertNotNil(params);
         
         NSString *expectedApiId = [NSString stringWithFormat:@"%ld", (long)MSALTelemetryApiIdAcquireWithTokenParameters];
         XCTAssertEqualObjects(params.telemetryApiId, expectedApiId);
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://login.microsoftonline.com/contoso.com");
         XCTAssertEqualObjects(params.target, @"fakescope1 fakescope2");
         XCTAssertEqualObjects(params.oidcScope, @"openid profile offline_access");
         XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
         XCTAssertEqualObjects(params.redirectUri, UNIT_TEST_DEFAULT_REDIRECT_URI);
         XCTAssertEqualObjects(params.extraURLQueryParameters, (@{ @"slice" : @"slice", @"dc" : @"dc", @"eqp1" : @"val1", @"eqp2" : @"val2" }));
         XCTAssertEqualObjects(params.correlationId, correlationId);
         XCTAssertEqualObjects(params.extraAuthorizeURLQueryParameters, (@{}));
         XCTAssertEqualObjects(params.loginHint, @"fakeuser@contoso.com");
         XCTAssertEqualObjects(params.extraScopesToConsent, @"fakescope3");
         XCTAssertEqual(params.promptType, MSIDPromptTypeConsent);
         
         completionBlock(nil, nil);
     }];
    
    authority = [@"https://login.microsoftonline.com/contoso.com" msalAuthority];
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
#if TARGET_OS_IPHONE
    UIViewController *parentController = nil;
#else
    NSViewController *parentController = nil;
#endif
    
    MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:parentController];
    webParameters.webviewType = MSALWebviewTypeWKWebView;
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"]
                                                                                      webviewParameters:webParameters];
    
    parameters.promptType = MSALPromptTypeConsent;
    parameters.extraScopesToConsent = @[@"fakescope3"];
    parameters.loginHint = @"fakeuser@contoso.com";
    parameters.extraQueryParameters = @{ @"eqp1" : @"val1", @"eqp2" : @"val2" };
    parameters.authority = authority;
    parameters.correlationId = correlationId;
    
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
         XCTAssertNil(result);
         XCTAssertNotNil(error);
     }];
}

#pragma mark - acquireToken using User

- (void)testAcquireScopesWithAccount
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"1.1234-5678-90abcdefg" objectId:nil tenantId:nil];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"user@contoso.com"
                                                   homeAccountId:accountId
                                                     environment:@"login.microsoftonline.com"
                                                  tenantProfiles:nil];
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         
         MSIDInteractiveTokenRequestParameters *params = [obj interactiveRequestParamaters];
         XCTAssertNotNil(params);
         
         NSString *expectedApiId = [NSString stringWithFormat:@"%ld", (long)MSALTelemetryApiIdAcquireWithTokenParameters];
         XCTAssertEqualObjects(params.telemetryApiId, expectedApiId);
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://login.microsoftonline.com/common");
         XCTAssertEqualObjects(params.providedAuthority.url.absoluteString, @"https://login.microsoftonline.com/common");
         XCTAssertEqualObjects(params.target, @"fakescope1 fakescope2");
         XCTAssertEqualObjects(params.oidcScope, @"openid profile offline_access");
         XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
         XCTAssertEqualObjects(params.redirectUri, UNIT_TEST_DEFAULT_REDIRECT_URI);
         XCTAssertEqualObjects(params.extraURLQueryParameters, (@{ @"slice" : @"slice", @"dc" : @"dc" }));
         XCTAssertNotNil(params.correlationId);
         XCTAssertTrue(params.extraAuthorizeURLQueryParameters.count == 0);
         XCTAssertNil(params.loginHint);
         XCTAssertNil(params.extraScopesToConsent);
         XCTAssertEqual(params.promptType, MSIDPromptTypePromptIfNecessary);
         
         XCTAssertEqualObjects(params.accountIdentifier, account.lookupAccountIdentifier);
         
         completionBlock(nil, nil);
     }];
    
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
    
    MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"]
                                                                                      webviewParameters:webParameters];
    parameters.account = account;
    
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
    }];
}

- (void)testAcquireScopesUserUiBehaviorEQP
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"1.1234-5678-90abcdefg" objectId:nil tenantId:nil];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"user@contoso.com"
                                                   homeAccountId:accountId
                                                     environment:@"login.microsoftonline.com"
                                                  tenantProfiles:nil];
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         
         MSIDInteractiveTokenRequestParameters *params = [obj interactiveRequestParamaters];
         XCTAssertNotNil(params);
         
         NSString *expectedApiId = [NSString stringWithFormat:@"%ld", (long)MSALTelemetryApiIdAcquireWithTokenParameters];
         XCTAssertEqualObjects(params.telemetryApiId, expectedApiId);
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://login.microsoftonline.com/common");
         XCTAssertEqualObjects(params.target, @"fakescope1 fakescope2");
         XCTAssertEqualObjects(params.oidcScope, @"openid profile offline_access");
         XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
         XCTAssertEqualObjects(params.redirectUri, UNIT_TEST_DEFAULT_REDIRECT_URI);
         XCTAssertEqualObjects(params.extraURLQueryParameters, (@{ @"slice" : @"slice", @"dc" : @"dc", @"eqp1" : @"val1", @"eqp2" : @"val2" }));
         XCTAssertNotNil(params.correlationId);
         XCTAssertEqualObjects(params.extraAuthorizeURLQueryParameters, (@{}));
         XCTAssertNil(params.loginHint);
         XCTAssertNil(params.extraScopesToConsent);
         XCTAssertEqual(params.promptType, MSIDPromptTypePromptIfNecessary);
         XCTAssertEqualObjects(params.accountIdentifier, account.lookupAccountIdentifier);
         
         completionBlock(nil, nil);
     }];
    
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
#if TARGET_OS_IPHONE
    UIViewController *parentController = nil;
#else
    NSViewController *parentController = nil;
#endif
    
    MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:parentController];
    webParameters.webviewType = MSALWebviewTypeWKWebView;
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"]
                                                                                      webviewParameters:webParameters];
    
    parameters.promptType = MSALPromptTypeDefault;
    parameters.account = account;
    parameters.extraQueryParameters = @{ @"eqp1" : @"val1", @"eqp2" : @"val2" };
    
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
         XCTAssertNil(result);
         XCTAssertNotNil(error);
     }];
}

- (void)testAcquireScopesAddlScopesUserUiBehaviorEQPAuthorityCorrelationId
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    __block NSUUID *correlationId = [NSUUID new];
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"1.1234-5678-90abcdefg" objectId:nil tenantId:nil];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"user@contoso.com"
                                                   homeAccountId:accountId
                                                     environment:@"login.microsoftonline.com"
                                                  tenantProfiles:nil];
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDLocalInteractiveController class]
                              block:(id)^(MSIDLocalInteractiveController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDLocalInteractiveController class]]);
         
         MSIDInteractiveTokenRequestParameters *params = [obj interactiveRequestParamaters];
         XCTAssertNotNil(params);
         
         NSString *expectedApiId = [NSString stringWithFormat:@"%ld", (long)MSALTelemetryApiIdAcquireWithTokenParameters];
         XCTAssertEqualObjects(params.telemetryApiId, expectedApiId);
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://login.microsoftonline.com/contoso.com");
         XCTAssertEqualObjects(params.providedAuthority.url.absoluteString, @"https://login.microsoftonline.com/contoso.com");
         XCTAssertEqualObjects(params.target, @"fakescope1 fakescope2");
         XCTAssertEqualObjects(params.oidcScope, @"openid profile offline_access");
         XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
         XCTAssertEqualObjects(params.redirectUri, UNIT_TEST_DEFAULT_REDIRECT_URI);
         XCTAssertEqualObjects(params.extraURLQueryParameters, (@{ @"slice" : @"slice", @"dc" : @"dc", @"eqp1" : @"val1", @"eqp2" : @"val2" }));
         XCTAssertEqualObjects(params.correlationId, correlationId);
         XCTAssertEqualObjects(params.extraAuthorizeURLQueryParameters, (@{}));
         XCTAssertNil(params.loginHint);
         XCTAssertEqualObjects(params.accountIdentifier, account.lookupAccountIdentifier);
         XCTAssertEqualObjects(params.extraScopesToConsent, @"fakescope3");
         XCTAssertEqual(params.promptType, MSIDPromptTypePromptIfNecessary);
         
         completionBlock(nil, nil);
     }];
    
    authority = [@"https://login.microsoftonline.com/contoso.com" msalAuthority];
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;

#if TARGET_OS_IPHONE
    UIViewController *parentController = nil;
#else
    NSViewController *parentController = nil;
#endif
    
    MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:parentController];
    webParameters.webviewType = MSALWebviewTypeWKWebView;
    MSALInteractiveTokenParameters *parameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"]
                                                                                      webviewParameters:webParameters];
    
    parameters.promptType = MSALPromptTypeDefault;
    parameters.extraScopesToConsent = @[@"fakescope3"];
    parameters.account = account;
    parameters.extraQueryParameters = @{ @"eqp1" : @"val1", @"eqp2" : @"val2" };
    parameters.authority = authority;
    parameters.correlationId = correlationId;
    
    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult *result, NSError *error)
     {
         XCTAssertNil(result);
         XCTAssertNotNil(error);
     }];
    
}

#pragma mark - acquireTokenSilent

- (void)testAcquireSilentScopesUser
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDSilentController class]
                              block:(id)^(MSIDSilentController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDSilentController class]]);
         
         MSIDRequestParameters *params = [obj requestParameters];
         XCTAssertNotNil(params);
         
         NSString *expectedApiId = [NSString stringWithFormat:@"%ld", (long)MSALTelemetryApiIdAcquireSilentWithTokenParameters];
         XCTAssertEqualObjects(params.telemetryApiId, expectedApiId);
         XCTAssertEqualObjects(params.accountIdentifier.displayableId, @"user@contoso.com");
         XCTAssertEqualObjects(params.accountIdentifier.homeAccountId, @"1.1234-5678-90abcdefg");
         XCTAssertEqualObjects(params.extraURLQueryParameters, (@{ @"slice" : @"slice", @"dc" : @"dc" }));
         
         XCTAssertEqualObjects(params.authority, [@"https://login.microsoftonline.com/1234-5678-90abcdefg" msalAuthority].msidAuthority);
         
         XCTAssertFalse(obj.forceRefresh);
         
         XCTAssertEqualObjects(params.target, @"fakescope1 fakescope2");
         XCTAssertEqualObjects(params.oidcScope, @"openid profile offline_access");
         XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
         
         XCTAssertNotNil(params.correlationId);
         
         completionBlock(nil, nil);
     }];
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"1.1234-5678-90abcdefg" objectId:@"1" tenantId:@"1234-5678-90abcdefg"];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"user@contoso.com"
                                                   homeAccountId:accountId
                                                     environment:@"login.microsoftonline.com"
                                                  tenantProfiles:nil];
    
    application.accountMetadataCache = self.accountMetadataCache;
    application.msalOauth2Provider = [MSALOauth2ProviderFactory oauthProviderForAuthority:authority
                                                                                 clientId:UNIT_TEST_CLIENT_ID
                                                                               tokenCache:self.tokenCacheAccessor
                                                                     accountMetadataCache:self.accountMetadataCache
                                                                                  context:nil
                                                                                    error:nil];
    // Save account metadata authority map from common to the specific tenant id.
    [self.accountMetadataCache updateAuthorityURL:[NSURL URLWithString:@"https://login.microsoftonline.com/1234-5678-90abcdefg"]
                                    forRequestURL:[NSURL URLWithString:@"https://login.microsoftonline.com/common"] homeAccountId:accountId.identifier
                                         clientId:UNIT_TEST_CLIENT_ID
                                    instanceAware:NO
                                          context:nil
                                            error:nil];
    
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"] account:account];
    
    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
    }];
}

- (void)testAcquireSilentScopesUserAuthority
{
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDSilentController class]
                              block:(id)^(MSIDSilentController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDSilentController class]]);
         
         MSIDRequestParameters *params = [obj requestParameters];
         XCTAssertNotNil(params);
         
         NSString *expectedApiId = [NSString stringWithFormat:@"%ld", (long)MSALTelemetryApiIdAcquireSilentWithTokenParameters];
         XCTAssertEqualObjects(params.telemetryApiId, expectedApiId);
         XCTAssertEqualObjects(params.accountIdentifier.displayableId, @"user@contoso.com");
         XCTAssertEqualObjects(params.accountIdentifier.homeAccountId, @"1.1234-5678-90abcdefg");
         XCTAssertEqualObjects(params.extraURLQueryParameters, (@{ @"slice" : @"slice", @"dc" : @"dc" }));
         
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://login.microsoftonline.com/1234-5678-90abcdefg");
         XCTAssertEqualObjects(params.providedAuthority.url.absoluteString, @"https://login.microsoftonline.com/common");
         
         XCTAssertFalse(obj.forceRefresh);
         
         XCTAssertEqualObjects(params.target, @"fakescope1 fakescope2");
         XCTAssertEqualObjects(params.oidcScope, @"openid profile offline_access");
         XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
         
         XCTAssertNotNil(params.correlationId);
         
         completionBlock(nil, nil);
     }];
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"1.1234-5678-90abcdefg" objectId:@"1" tenantId:@"1234-5678-90abcdefg"];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"user@contoso.com"
                                                   homeAccountId:accountId
                                                     environment:@"login.microsoftonline.com"
                                                  tenantProfiles:nil];
    
    // Save account metadata authority map from common to the specific tenant id.
    [self.accountMetadataCache updateAuthorityURL:[NSURL URLWithString:@"https://login.microsoftonline.com/1234-5678-90abcdefg"]
                                    forRequestURL:[NSURL URLWithString:@"https://login.microsoftonline.com/common"]
                                    homeAccountId:@"1.1234-5678-90abcdefg"
                                         clientId:UNIT_TEST_CLIENT_ID instanceAware:NO context:nil error:nil];
    
    application.accountMetadataCache = self.accountMetadataCache;
    application.msalOauth2Provider = [MSALOauth2ProviderFactory oauthProviderForAuthority:authority
                                                                                 clientId:UNIT_TEST_CLIENT_ID
                                                                               tokenCache:self.tokenCacheAccessor
                                                                     accountMetadataCache:self.accountMetadataCache
                                                                                  context:nil
                                                                                    error:nil];
    
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"] account:account];
    parameters.authority = authority;
    
    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
    }];
}

- (void)testAcquireTokenSilent_whenNoAuthority_andCommonAuthorityInPublicClientApplication_andNoAccountMetadata_shouldUseHomeAuthority
{
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDSilentController class]
                              block:(id)^(MSIDSilentController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDSilentController class]]);
         
         MSIDRequestParameters *params = [obj requestParameters];
         XCTAssertNotNil(params);
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://login.microsoftonline.com/1234-5678-90abcdefg");
         completionBlock(nil, nil);
     }];
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"1.1234-5678-90abcdefg" objectId:@"1" tenantId:@"1234-5678-90abcdefg"];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"user@contoso.com"
                                                   homeAccountId:accountId
                                                     environment:@"login.microsoftonline.com"
                                                  tenantProfiles:nil];
    
    application.accountMetadataCache = self.accountMetadataCache;
    application.msalOauth2Provider = [MSALOauth2ProviderFactory oauthProviderForAuthority:authority
                                                                                 clientId:UNIT_TEST_CLIENT_ID
                                                                               tokenCache:self.tokenCacheAccessor
                                                                     accountMetadataCache:self.accountMetadataCache
                                                                                  context:nil
                                                                                    error:nil];
    
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"] account:account];
    
    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
    }];
}

- (void)testAcquireSilentScopesUser_whenNoAuthority_andCommonAuthorityInPublicClientApplication_shouldUseAccountHomeAuthority
{
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDSilentController class]
                              block:(id)^(MSIDSilentController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDSilentController class]]);
         
         MSIDRequestParameters *params = [obj requestParameters];
         XCTAssertNotNil(params);
         
         NSString *expectedApiId = [NSString stringWithFormat:@"%ld", (long)MSALTelemetryApiIdAcquireSilentWithTokenParameters];
         XCTAssertEqualObjects(params.telemetryApiId, expectedApiId);
         XCTAssertEqualObjects(params.accountIdentifier.displayableId, @"user@contoso.com");
         XCTAssertEqualObjects(params.accountIdentifier.homeAccountId, @"1.1234-5678-90abcdefg");
         XCTAssertEqualObjects(params.extraURLQueryParameters, (@{ @"slice" : @"slice", @"dc" : @"dc" }));
         
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://login.microsoftonline.com/1234-5678-90abcdefg");
         
         XCTAssertFalse(obj.forceRefresh);
         
         XCTAssertEqualObjects(params.target, @"fakescope1 fakescope2");
         XCTAssertEqualObjects(params.oidcScope, @"openid profile offline_access");
         XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
         
         XCTAssertNotNil(params.correlationId);
         
         completionBlock(nil, nil);
     }];
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"1.1234-5678-90abcdefg" objectId:@"1" tenantId:@"1234-5678-90abcdefg"];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"user@contoso.com"
                                                   homeAccountId:accountId
                                                     environment:@"login.microsoftonline.com"
                                                  tenantProfiles:nil];
    
    application.accountMetadataCache = self.accountMetadataCache;
    application.msalOauth2Provider = [MSALOauth2ProviderFactory oauthProviderForAuthority:authority
                                                                                 clientId:UNIT_TEST_CLIENT_ID
                                                                               tokenCache:self.tokenCacheAccessor
                                                                     accountMetadataCache:self.accountMetadataCache
                                                                                  context:nil
                                                                                    error:nil];
    // Save account metadata authority map from common to the specific tenant id.
    [self.accountMetadataCache updateAuthorityURL:[NSURL URLWithString:@"https://login.microsoftonline.com/1234-5678-90abcdefg"]
                                    forRequestURL:[NSURL URLWithString:@"https://login.microsoftonline.com/common"] homeAccountId:accountId.identifier clientId:UNIT_TEST_CLIENT_ID instanceAware:NO context:nil error:nil];
    
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"] account:account];
    
    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
    }];
}

- (void)testAcquireSilentScopesUser_whenNoAuthority_andNonCommonAuthorityInPublicClientApplication_shouldUseThatAuthority
{
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/custom_guest_tenant" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDSilentController class]
                              block:(id)^(MSIDSilentController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDSilentController class]]);
         
         MSIDRequestParameters *params = [obj requestParameters];
         XCTAssertNotNil(params);
         
         NSString *expectedApiId = [NSString stringWithFormat:@"%ld", (long)MSALTelemetryApiIdAcquireSilentWithTokenParameters];
         XCTAssertEqualObjects(params.telemetryApiId, expectedApiId);
         XCTAssertEqualObjects(params.accountIdentifier.displayableId, @"user@contoso.com");
         XCTAssertEqualObjects(params.accountIdentifier.homeAccountId, @"1.1234-5678-90abcdefg");
         XCTAssertEqualObjects(params.extraURLQueryParameters, (@{ @"slice" : @"slice", @"dc" : @"dc" }));
         
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://login.microsoftonline.com/custom_guest_tenant");
         
         XCTAssertFalse(obj.forceRefresh);
         
         XCTAssertEqualObjects(params.target, @"fakescope1 fakescope2");
         XCTAssertEqualObjects(params.oidcScope, @"openid profile offline_access");
         XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
         
         XCTAssertNotNil(params.correlationId);
         
         completionBlock(nil, nil);
     }];
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"1.1234-5678-90abcdefg" objectId:@"1" tenantId:@"1234-5678-90abcdefg"];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"user@contoso.com"
                                                   homeAccountId:accountId
                                                     environment:@"login.microsoftonline.com"
                                                  tenantProfiles:nil];
    
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"] account:account];
    
    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult *result, NSError *error)
     {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
    }];
}

- (void)testAcquireSilentScopesUser_whenNilAuthority_andNonCommonAuthorityInPublicClientApplication_shouldUseThatAuthority
{
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/custom_guest_tenant" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDSilentController class]
                              block:(id)^(MSIDSilentController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDSilentController class]]);
         
         MSIDRequestParameters *params = [obj requestParameters];
         XCTAssertNotNil(params);
         
         NSString *expectedApiId = [NSString stringWithFormat:@"%ld", (long)MSALTelemetryApiIdAcquireSilentWithTokenParameters];
         XCTAssertEqualObjects(params.telemetryApiId, expectedApiId);
         XCTAssertEqualObjects(params.accountIdentifier.displayableId, @"user@contoso.com");
         XCTAssertEqualObjects(params.accountIdentifier.homeAccountId, @"1.1234-5678-90abcdefg");
         XCTAssertEqualObjects(params.extraURLQueryParameters, (@{ @"slice" : @"slice", @"dc" : @"dc" }));
         
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://login.microsoftonline.com/custom_guest_tenant");
         
         XCTAssertFalse(obj.forceRefresh);
         
         XCTAssertEqualObjects(params.target, @"fakescope1 fakescope2");
         XCTAssertEqualObjects(params.oidcScope, @"openid profile offline_access");
         XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
         
         XCTAssertNotNil(params.correlationId);
         
         completionBlock(nil, nil);
     }];
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"1.1234-5678-90abcdefg" objectId:@"1" tenantId:@"1234-5678-90abcdefg"];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"user@contoso.com"
                                                   homeAccountId:accountId
                                                     environment:@"login.microsoftonline.com"
                                                  tenantProfiles:nil];
    
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"] account:account];
    
    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult *result, NSError *error)
     {
         XCTAssertNil(result);
         XCTAssertNotNil(error);
     }];
    
}

- (void)testAcquireSilentScopesUserAuthorityForceRefreshCorrelationId_andCustomKeychainGroup
{
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    config.sliceConfig = [MSALSliceConfig configWithSlice:@"slice" dc:@"dc"];
    config.cacheConfig.keychainSharingGroup = @"com.mycustom.group";
    
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    __block NSUUID *correlationId = [NSUUID new];
    
    [MSIDTestSwizzle instanceMethod:@selector(acquireToken:)
                              class:[MSIDSilentController class]
                              block:(id)^(MSIDSilentController *obj, MSIDRequestCompletionBlock completionBlock)
     {
         XCTAssertTrue([obj isKindOfClass:[MSIDSilentController class]]);
         
         MSIDRequestParameters *params = [obj requestParameters];
         XCTAssertNotNil(params);
         
         NSString *expectedApiId = [NSString stringWithFormat:@"%ld", (long)MSALTelemetryApiIdAcquireSilentWithTokenParameters];
         XCTAssertEqualObjects(params.telemetryApiId, expectedApiId);
         XCTAssertEqualObjects(params.accountIdentifier.displayableId, @"user@contoso.com");
         XCTAssertEqualObjects(params.accountIdentifier.homeAccountId, @"1.1234-5678-90abcdefg");
         XCTAssertEqualObjects(params.extraURLQueryParameters, (@{ @"slice" : @"slice", @"dc" : @"dc" }));
         
         XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://login.microsoftonline.com/1234-5678-90abcdefg");
         
         XCTAssertTrue(obj.forceRefresh);
         
         XCTAssertEqualObjects(params.correlationId, correlationId);
         XCTAssertEqualObjects(params.target, @"fakescope1 fakescope2");
         XCTAssertEqualObjects(params.oidcScope, @"openid profile offline_access");
         XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
         XCTAssertEqualObjects(params.keychainAccessGroup, @"com.mycustom.group");
         
         XCTAssertNotNil(params.correlationId);
         
         completionBlock(nil, nil);
     }];
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"1.1234-5678-90abcdefg" objectId:@"1" tenantId:@"1234-5678-90abcdefg"];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"user@contoso.com"
                                                   homeAccountId:accountId
                                                     environment:@"login.microsoftonline.com"
                                                  tenantProfiles:nil];
    
    application.accountMetadataCache = self.accountMetadataCache;
    application.msalOauth2Provider = [MSALOauth2ProviderFactory oauthProviderForAuthority:authority
                                                                                 clientId:UNIT_TEST_CLIENT_ID
                                                                               tokenCache:self.tokenCacheAccessor
                                                                     accountMetadataCache:self.accountMetadataCache
                                                                                  context:nil
                                                                                    error:nil];
    application.msalOauth2Provider = [MSALOauth2ProviderFactory oauthProviderForAuthority:authority
                                                                                 clientId:UNIT_TEST_CLIENT_ID
                                                                               tokenCache:self.tokenCacheAccessor
                                                                     accountMetadataCache:self.accountMetadataCache
                                                                                  context:nil
                                                                                    error:nil];
    
    // Save account metadata authority map from common to the specific tenant id.
    [self.accountMetadataCache updateAuthorityURL:[NSURL URLWithString:@"https://login.microsoftonline.com/1234-5678-90abcdefg"]
                                    forRequestURL:[NSURL URLWithString:@"https://login.microsoftonline.com/common"] homeAccountId:accountId.identifier clientId:UNIT_TEST_CLIENT_ID instanceAware:NO context:nil error:nil];
    
    MSALSilentTokenParameters *silentParameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"fakescope1", @"fakescope2"] account:account];
    silentParameters.correlationId = correlationId;
    silentParameters.forceRefresh = YES;
    silentParameters.authority = authority;
    
    [application acquireTokenSilentWithParameters:silentParameters
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error) {
        
                XCTAssertNil(result);
                XCTAssertNotNil(error);
    }];
}
#if TARGET_OS_OSX
- (void)testGetDeviceInfo_whenBrokerEnabled_andFoundDeviceInfo_shouldReturnDeviceInfoWithPlatformSSOStatus
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    
    NSArray *querySchemes = @[@"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    
    XCTAssertNotNil(application);
      
    XCTestExpectation *expectation = [self expectationWithDescription:@"Execute request"];
    
    [MSIDTestSwizzle instanceMethod:@selector(deviceInfoWithRequestParameters:completionBlock:)
                              class:[MSALDeviceInfoProvider  class]
                              block:(id)^(id obj, MSIDRequestParameters *requestParameters, MSALDeviceInformationCompletionBlock callback)
    {
        [expectation fulfill];
        
        MSIDDeviceInfo *msidDeviceInfo = [MSIDDeviceInfo new];
        msidDeviceInfo.deviceMode = MSIDDeviceModeShared;

        msidDeviceInfo.platformSSOStatus = MSIDPlatformSSOEnabledAndRegistered;
        
        NSMutableDictionary *extraDeviceInfoDict = [NSMutableDictionary new];
        extraDeviceInfoDict[MSID_BROKER_MDM_ID_KEY] = @"mdmId";
        extraDeviceInfoDict[MSID_ENROLLED_USER_OBJECT_ID_KEY] = @"objectId";
        msidDeviceInfo.extraDeviceInfo = extraDeviceInfoDict;
        MSALDeviceInformation *deviceInfo = [[MSALDeviceInformation alloc] initWithMSIDDeviceInfo:msidDeviceInfo];
        
        callback(deviceInfo, nil);
    }];
    
    XCTestExpectation *deviceInfoExpectation = [self expectationWithDescription:@"Get device info"];
    
    [application getDeviceInformationWithParameters:nil
                                    completionBlock:^(MSALDeviceInformation * _Nullable deviceInformation, NSError * _Nullable error)
    {
        XCTAssertNotNil(deviceInformation);
        XCTAssertNil(error);
        XCTAssertEqual(deviceInformation.deviceMode, MSALDeviceModeShared);
        XCTAssertEqual(deviceInformation.platformSSOStatus, MSALPlatformSSOEnabledAndRegistered);
        XCTAssertEqualObjects(deviceInformation.extraDeviceInformation[MSID_BROKER_MDM_ID_KEY], @"mdmId");
        XCTAssertEqualObjects(deviceInformation.extraDeviceInformation[MSID_ENROLLED_USER_OBJECT_ID_KEY], @"objectId");
        [deviceInfoExpectation fulfill];
    }];
    
    [self waitForExpectations:@[expectation, deviceInfoExpectation] timeout:1];
}
#endif

#if TARGET_OS_IPHONE

#pragma mark - allAccounts

- (void)testAllAccounts_whenNoAccountsExist_shouldReturnEmptyArrayNoError
{
    NSString *clientId = UNIT_TEST_CLIENT_ID;
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:&error];
    XCTAssertNil(error);
    application.tokenCache = self.tokenCacheAccessor;
    
    // Make sure no users are showing up in the cache
    NSArray *accounts = [application allAccounts:&error];
    XCTAssertNil(error);
    XCTAssertNotNil(accounts);
    XCTAssertEqual([accounts count], 0);
}

- (void)testAllAccounts_whenAccountExists_shouldReturnAccountNoError
{
    [self msalStoreTokenResponseInCache];
    
    NSString *clientId = UNIT_TEST_CLIENT_ID;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:nil];
    application.tokenCache = self.tokenCacheAccessor;
    
    NSError *error = nil;
    NSArray *accounts = [application allAccounts:&error];
    XCTAssertNil(error);
    XCTAssertNotNil(accounts);
    XCTAssertEqual([accounts count], 1);
    
    MSALAccount *account = accounts[0];
    XCTAssertEqualObjects(account.username, @"fakeuser@contoso.com");
    XCTAssertEqualObjects(account.environment, @"login.microsoftonline.com");
    XCTAssertEqualObjects(account.homeAccountId.identifier, @"myuid.utid");
    XCTAssertEqualObjects(account.homeAccountId.objectId, @"myuid");
    XCTAssertEqualObjects(account.homeAccountId.tenantId, @"utid");
    XCTAssertEqual(account.tenantProfiles.count, 1);
    XCTAssertTrue(account.tenantProfiles[0].isHomeTenantProfile);
}

- (void)testAllAccounts_when2AccountExists_shouldReturn2Accounts
{
    [self msalStoreTokenResponseInCacheWithAuthority:@"https://login.microsoftonline.com/common" uid:@"myuid"
                                                utid:@"utid"];
    [self msalStoreTokenResponseInCacheWithAuthority:@"https://example.com/common" uid:@"myuid2"
                                                utid:@"utid2"];
    
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    application.tokenCache = self.tokenCacheAccessor;
    
    NSError *error = nil;
    NSArray<MSALAccount *> *accounts = [application allAccounts:&error];
    XCTAssertNil(error);
    XCTAssertNotNil(accounts);
    XCTAssertEqual([accounts count], 2);
    
    MSALAccount *account;
    MSALAccount *account2;
    if ([@"login.microsoftonline.com" isEqualToString:accounts[0].environment])
    {
        account = accounts[0];
        account2 = accounts[1];
    }
    else
    {
        account = accounts[1];
        account2 = accounts[0];
    }
    
    XCTAssertEqualObjects(account.username, @"fakeuser@contoso.com");
    XCTAssertEqualObjects(account.environment, @"login.microsoftonline.com");
    XCTAssertEqualObjects(account.homeAccountId.identifier, @"myuid.utid");
    XCTAssertEqualObjects(account.homeAccountId.objectId, @"myuid");
    XCTAssertEqualObjects(account.homeAccountId.tenantId, @"utid");
    
    XCTAssertEqualObjects(account2.username, @"fakeuser@contoso.com");
    XCTAssertEqualObjects(account2.environment, @"example.com");
    XCTAssertEqualObjects(account2.homeAccountId.identifier, @"myuid2.utid2");
    XCTAssertEqualObjects(account2.homeAccountId.objectId, @"myuid2");
    XCTAssertEqualObjects(account2.homeAccountId.tenantId, @"utid2");
}

- (void)testAllAccount_whenFociTokenExistsForOtherClient_andAppMetadataWithSameFamilyIdInCache_shouldReturnAccountNoError
{
    //store at & rt in cache with foci flag
    MSIDAADV2TokenResponse *msidResponse = [MSALTestCacheTokenResponse msalDefaultTokenResponseWithFamilyId:@"1"];
    MSIDConfiguration *configuration = [MSALTestCacheTokenResponse msalDefaultConfigurationWithAuthority:@"https://login.microsoftonline.com/common"];
    
    BOOL result = [self.tokenCacheAccessor saveTokensWithConfiguration:configuration
                                                              response:msidResponse
                                                               factory:[MSIDAADV2Oauth2Factory new]
                                                               context:nil
                                                                 error:nil];
    XCTAssertTrue(result);
    XCTAssertEqual([[self.tokenCacheAccessor allTokensWithContext:nil error:nil] count], 4);
    
    NSString *clientId = @"myclient";

    [self.tokenCacheAccessor updateAppMetadataWithFamilyId:@"1" clientId:clientId authority:configuration.authority context:nil error:nil];

    // Retrieve cache for a different clientId
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[@"msauth.myclient"] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"myclient"];
    
    NSError *appError = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:&appError];
    XCTAssertNil(appError);
    application.tokenCache = self.tokenCacheAccessor;
    
    NSError *error = nil;
    NSArray *allAccounts = [application allAccounts:&error];
    
    XCTAssertNil(error);
    XCTAssertNotNil(allAccounts);
    XCTAssertEqual([allAccounts count], 1);
}

- (void)testAllAccount_whenFociTokenExistsForOtherClient_andAppMetadataWithNoFamilyIdInCache_shouldReturnNoAccountNoError
{
    //store at & rt in cache with foci flag
    MSIDAADV2TokenResponse *msidResponse = [MSALTestCacheTokenResponse msalDefaultTokenResponseWithFamilyId:@"1"];
    MSIDConfiguration *configuration = [MSALTestCacheTokenResponse msalDefaultConfigurationWithAuthority:@"https://login.microsoftonline.com/common"];
    
    NSError *error = nil;
    BOOL result = [self.tokenCacheAccessor saveTokensWithConfiguration:configuration
                                                              response:msidResponse
                                                               factory:[MSIDAADV2Oauth2Factory new]
                                                               context:nil
                                                                 error:&error];
    XCTAssertTrue(result);
    XCTAssertEqual([[self.tokenCacheAccessor allTokensWithContext:nil error:nil] count], 4);
    
    NSString *clientId = @"myclient";

    [self.tokenCacheAccessor updateAppMetadataWithFamilyId:@"" clientId:clientId authority:configuration.authority context:nil error:nil];

    // Retrieve cache for a different clientId
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[@"msauth.myclient"] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"myclient"];
    
    NSError *appError = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:&appError];
    XCTAssertNil(appError);
    application.tokenCache = self.tokenCacheAccessor;
    
    NSArray *allAccounts = [application allAccounts:&error];
    
    XCTAssertNil(error);
    XCTAssertNotNil(allAccounts);
    XCTAssertEqual([allAccounts count], 0);
}

- (void)testAllAccount_whenAccountExistsForOtherClient_andNotFociClient_shouldReturnNoAccountNoError
{
    //store at & rt in cache with foci flag
    MSIDAADV2TokenResponse *msidResponse = [MSALTestCacheTokenResponse msalDefaultTokenResponseWithFamilyId:nil];
    MSIDConfiguration *configuration = [MSALTestCacheTokenResponse msalDefaultConfigurationWithAuthority:@"https://login.microsoftonline.com/common"];
    
    NSError *error = nil;
    BOOL result = [self.tokenCacheAccessor saveTokensWithConfiguration:configuration
                                                              response:msidResponse
                                                               factory:[MSIDAADV2Oauth2Factory new]
                                                               context:nil
                                                                 error:&error];
    XCTAssertTrue(result);
    XCTAssertEqual([[self.tokenCacheAccessor allTokensWithContext:nil error:nil] count], 3);

    NSString *clientId = @"myclient";
    
    // Retrieve cache for a different clientId
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[@"msauth.myclient"] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"myclient"];
    
    NSError *appError = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:&appError];
    XCTAssertNil(appError);
    application.tokenCache = self.tokenCacheAccessor;
    
    NSArray *allAccounts = [application allAccounts:&error];
    
    XCTAssertNil(error);
    XCTAssertNotNil(allAccounts);
    XCTAssertEqual([allAccounts count], 0);
}


#if TARGET_OS_IPHONE
#pragma mark - All accounts from device
 
- (void)testAllAccountsFromDevice_whenBrokerEnabled_andEncounteredError_shouldReturnError
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityAuto;
    
    XCTAssertEqual([application allAccounts:nil].count, 0);
    
    [MSIDTestSwizzle classMethod:@selector(canPerformRequest)
                           class:[MSIDSSOExtensionGetAccountsRequest class]
                           block:(id)^(id obj)
    {
        return YES;
    }];
      
    XCTestExpectation *expectation = [self expectationWithDescription:@"Execute request"];
    
    [MSIDTestSwizzle instanceMethod:@selector(executeRequestWithCompletion:)
                              class:[MSIDSSOExtensionGetAccountsRequest  class]
                              block:(id)^(id obj, MSIDGetAccountsRequestCompletionBlock callback)
    {
        [expectation fulfill];
        
        NSError *error = MSIDCreateError(MSIDErrorDomain, MSIDErrorInteractionRequired, @"test error", nil, nil, nil, nil, nil, NO);
        callback(nil, NO, error);
    }];
    
    XCTestExpectation *accountsExpectation = [self expectationWithDescription:@"Accounts from device"];
    
    MSALAccountEnumerationParameters *params = [[MSALAccountEnumerationParameters alloc] initWithIdentifier:@"uid.utid"];
    
    [application accountsFromDeviceForParameters:params
                                 completionBlock:^(NSArray<MSALAccount *> * _Nullable accounts, NSError * _Nullable error) {
        
        XCTAssertNil(accounts);
        XCTAssertNotNil(error);
        XCTAssertEqualObjects(error.domain, MSALErrorDomain);
        XCTAssertEqual(error.code, MSALErrorInteractionRequired);
        [accountsExpectation fulfill];
        
    }];
    
    [self waitForExpectations:@[expectation, accountsExpectation] timeout:1];
}

- (void)testAllAccountsFromDevice_whenBrokerEnabled_andFoundAccounts_shouldReturnAccounts
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    
    NSArray *querySchemes = @[@"myotherscheme", @"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];
    
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityAuto;
    
    XCTAssertEqual([application allAccounts:nil].count, 0);
    
    [MSIDTestSwizzle classMethod:@selector(canPerformRequest)
                           class:[MSIDSSOExtensionGetAccountsRequest class]
                           block:(id)^(id obj)
    {
        return YES;
    }];
      
    XCTestExpectation *expectation = [self expectationWithDescription:@"Execute request"];
    
    [MSIDTestSwizzle instanceMethod:@selector(executeRequestWithCompletion:)
                              class:[MSIDSSOExtensionGetAccountsRequest  class]
                              block:(id)^(id obj, MSIDGetAccountsRequestCompletionBlock callback)
    {
        [expectation fulfill];
        
        MSIDAccount *account2 = [MSIDAccount new];
        account2.accountIdentifier = [[MSIDAccountIdentifier alloc] initWithDisplayableId:@"user@contoso.com" homeAccountId:@"uid.tid"];
        account2.environment = @"login.windows.net";
        
        MSIDAccount *account3 = [MSIDAccount new];
        account3.accountIdentifier = [[MSIDAccountIdentifier alloc] initWithDisplayableId:@"user2@contoso.com" homeAccountId:@"uid2.utid"];
        account3.environment = @"login.windows.net";
        
        callback(@[account2, account3], NO, nil);
    }];
    
    XCTestExpectation *accountsExpectation = [self expectationWithDescription:@"Accounts from device"];
    
    MSALAccountEnumerationParameters *params = [MSALAccountEnumerationParameters new];
    
    [application accountsFromDeviceForParameters:params
                                 completionBlock:^(NSArray<MSALAccount *> * _Nullable accounts, NSError * _Nullable error) {
        
        XCTAssertNotNil(accounts);
        XCTAssertEqual([accounts count], 2);
        
        MSALAccount *firstAccount = accounts[0];
        XCTAssertEqualObjects(firstAccount.identifier, @"uid.tid");
        
        MSALAccount *secondAccount = accounts[1];
        XCTAssertEqualObjects(secondAccount.identifier, @"uid2.utid");
        
        XCTAssertNil(error);
        [accountsExpectation fulfill];
        
    }];
    
    [self waitForExpectations:@[expectation, accountsExpectation] timeout:1];
}

- (void)testAllAccountsFromDevice_whenBrokerEnabled_andFoundAccounts_andAccountEnumerationParametersProvided_shouldReturnFilteredAccounts
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    
    NSArray *querySchemes = @[@"myotherscheme", @"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];
    
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityAuto;
    
    XCTAssertEqual([application allAccounts:nil].count, 0);
    
    [MSIDTestSwizzle classMethod:@selector(canPerformRequest)
                           class:[MSIDSSOExtensionGetAccountsRequest class]
                           block:(id)^(id obj)
    {
        return YES;
    }];
          
    [MSIDTestSwizzle instanceMethod:@selector(executeRequestWithCompletion:)
                              class:[MSIDSSOExtensionGetAccountsRequest  class]
                              block:(id)^(id obj, MSIDGetAccountsRequestCompletionBlock callback)
    {
        MSIDAccount *account2 = [MSIDAccount new];
        account2.accountIdentifier = [[MSIDAccountIdentifier alloc] initWithDisplayableId:@"user@contoso.com" homeAccountId:@"uid.tid"];
        account2.environment = @"login.windows.net";
        account2.localAccountId = @"local.oid";
        
        MSIDAccount *account3 = [MSIDAccount new];
        account3.accountIdentifier = [[MSIDAccountIdentifier alloc] initWithDisplayableId:@"user2@contoso.com" homeAccountId:@"uid2.utid"];
        account3.environment = @"login.windows.net";
        account3.localAccountId = @"local.oid2";
        
        callback(@[account2, account3], NO, nil);
    }];
    
    XCTestExpectation *accountIdExpectation = [self expectationWithDescription:@"Accounts from device filtered by identifier"];
    
    // 1. Filter by home account id
    MSALAccountEnumerationParameters *params = [[MSALAccountEnumerationParameters alloc] initWithIdentifier:@"uid2.utid"];
    
    [application accountsFromDeviceForParameters:params
                                 completionBlock:^(NSArray<MSALAccount *> * _Nullable accounts, NSError * _Nullable error) {
        
        XCTAssertNotNil(accounts);
        XCTAssertEqual([accounts count], 1);
        
        MSALAccount *firstAccount = accounts[0];
        XCTAssertEqualObjects(firstAccount.identifier, @"uid2.utid");
        
        XCTAssertNil(error);
        [accountIdExpectation fulfill];
        
    }];
    
    [self waitForExpectations:@[accountIdExpectation] timeout:1];
    
    XCTestExpectation *usernameExpectation = [self expectationWithDescription:@"Accounts from device filtered by username"];
    
    // 2. Filter by username
    params = [[MSALAccountEnumerationParameters alloc] initWithIdentifier:nil username:@"user2@contoso.com"];
    
    [application accountsFromDeviceForParameters:params
                                 completionBlock:^(NSArray<MSALAccount *> * _Nullable accounts, NSError * _Nullable error) {
        
        XCTAssertNotNil(accounts);
        XCTAssertEqual([accounts count], 1);
        
        MSALAccount *firstAccount = accounts[0];
        XCTAssertEqualObjects(firstAccount.identifier, @"uid2.utid");
        
        XCTAssertNil(error);
        [usernameExpectation fulfill];
        
    }];
    
    [self waitForExpectations:@[usernameExpectation] timeout:1];
    
    XCTestExpectation *localAccountIdExpectation = [self expectationWithDescription:@"Accounts from device filtered by tenant profile identifier"];
    
    // 3. Filter by local id
    params = [[MSALAccountEnumerationParameters alloc] initWithTenantProfileIdentifier:@"local.oid2"];
    
    [application accountsFromDeviceForParameters:params
                                 completionBlock:^(NSArray<MSALAccount *> * _Nullable accounts, NSError * _Nullable error) {
        
        XCTAssertNotNil(accounts);
        XCTAssertEqual([accounts count], 1);
        
        MSALAccount *firstAccount = accounts[0];
        XCTAssertEqualObjects(firstAccount.identifier, @"uid2.utid");
        
        XCTAssertNil(error);
        [localAccountIdExpectation fulfill];
        
    }];
    
    [self waitForExpectations:@[localAccountIdExpectation] timeout:1];
    
    XCTestExpectation *combinedExpectation = [self expectationWithDescription:@"Accounts from device filtered by username and account id"];
    
    // 4. Filter by both accountId and username
    params = [[MSALAccountEnumerationParameters alloc] initWithIdentifier:@"uid2.utid" username:@"nonexistent@contoso.com"];
    
    [application accountsFromDeviceForParameters:params
                                 completionBlock:^(NSArray<MSALAccount *> * _Nullable accounts, NSError * _Nullable error) {
        
        XCTAssertNotNil(accounts);
        XCTAssertEqual([accounts count], 0);
        
        XCTAssertNil(error);
        [combinedExpectation fulfill];
        
    }];
    
    [self waitForExpectations:@[combinedExpectation] timeout:1];
}

#pragma mark - Get device info

- (void)testGetDeviceInfo_whenBrokerEnabled_andFoundDeviceInfo_shouldReturnDeviceInfoAndNilError
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    
    NSArray *querySchemes = @[@"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    
    XCTAssertNotNil(application);
      
    XCTestExpectation *expectation = [self expectationWithDescription:@"Execute request"];
    
    [MSIDTestSwizzle instanceMethod:@selector(deviceInfoWithRequestParameters:completionBlock:)
                              class:[MSALDeviceInfoProvider  class]
                              block:(id)^(id obj, MSIDRequestParameters *requestParameters, MSALDeviceInformationCompletionBlock callback)
    {
        [expectation fulfill];
        
        MSIDDeviceInfo *msidDeviceInfo = [MSIDDeviceInfo new];
        msidDeviceInfo.deviceMode = MSIDDeviceModeShared;
#if TARGET_OS_IPHONE
        NSMutableDictionary *extraDeviceInfoDict = [NSMutableDictionary new];
        extraDeviceInfoDict[MSID_BROKER_MDM_ID_KEY] = @"mdmId";
        extraDeviceInfoDict[MSID_ENROLLED_USER_OBJECT_ID_KEY] = @"objectId";
        extraDeviceInfoDict[MSID_IS_CALLER_MANAGED_KEY] = @"0";
#endif
        
        msidDeviceInfo.extraDeviceInfo = extraDeviceInfoDict;
        MSALDeviceInformation *deviceInfo = [[MSALDeviceInformation alloc] initWithMSIDDeviceInfo:msidDeviceInfo];
        
        callback(deviceInfo, nil);
    }];
    
    XCTestExpectation *deviceInfoExpectation = [self expectationWithDescription:@"Get device info"];
    
    [application getDeviceInformationWithParameters:nil
                                    completionBlock:^(MSALDeviceInformation * _Nullable deviceInformation, NSError * _Nullable error)
    {
        XCTAssertNotNil(deviceInformation);
        XCTAssertNil(error);
        XCTAssertEqual(deviceInformation.deviceMode, MSALDeviceModeShared);
#if TARGET_OS_IPHONE
        XCTAssertEqualObjects(deviceInformation.extraDeviceInformation[MSID_BROKER_MDM_ID_KEY], @"mdmId");
        XCTAssertEqualObjects(deviceInformation.extraDeviceInformation[MSID_ENROLLED_USER_OBJECT_ID_KEY], @"objectId");
        XCTAssertEqualObjects(deviceInformation.extraDeviceInformation[MSID_IS_CALLER_MANAGED_KEY], @"0");
#endif
        [deviceInfoExpectation fulfill];
    }];
    
    [self waitForExpectations:@[expectation, deviceInfoExpectation] timeout:1];
}

- (void)testGetWPJMetaDataDeviceWithParameters_whenTenantIdNil
{
    [MSIDTestSwizzle classMethod:@selector(getRegisteredDeviceMetadataInformation:tenantId:usePrimaryFormat:)
                           class:[MSIDWorkPlaceJoinUtil class]
                           block:(id<MSIDRequestContext>)^(id<MSIDRequestContext>_Nullable context)
    {
        NSMutableDictionary *deviceMetadata = [NSMutableDictionary new];
        [deviceMetadata setValue:@"TestDevID" forKey:@"aadDeviceIdentifier"];
        [deviceMetadata setValue:@"TestUPN" forKey:@"userPrincipalName"];
        [deviceMetadata setValue:@"TestTenantID" forKey:@"aadTenantIdentifier"];
        return deviceMetadata;
    }];

    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    
    NSArray *querySchemes = @[@"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    
    XCTAssertNotNil(application);
    
    XCTestExpectation *deviceInfoExpectation = [self expectationWithDescription:@"Get WPJMetaDataDevice info"];
    
    [application getWPJMetaDataDeviceWithParameters:nil
                                        forTenantId:nil
                                    completionBlock:^(MSALWPJMetaData * _Nullable msalPJMetaDataInformation, NSError * _Nullable error)
    {
        XCTAssertNotNil(msalPJMetaDataInformation);
        XCTAssertNil(error);
        XCTAssertEqual(msalPJMetaDataInformation.extraDeviceInformation.count, 3);
        XCTAssertEqualObjects(msalPJMetaDataInformation.extraDeviceInformation[@"aadDeviceIdentifier"], @"TestDevID");
        XCTAssertEqualObjects(msalPJMetaDataInformation.extraDeviceInformation[@"userPrincipalName"], @"TestUPN");
        XCTAssertEqualObjects(msalPJMetaDataInformation.extraDeviceInformation[@"aadTenantIdentifier"], @"TestTenantID");
        [deviceInfoExpectation fulfill];
    }];
    
    [self waitForExpectations:@[deviceInfoExpectation] timeout:1];
}

- (void)testGetWPJMetaDataDeviceWithParameters_whenTenantIdNonNil
{
    [MSIDTestSwizzle classMethod:@selector(getRegisteredDeviceMetadataInformation:tenantId:usePrimaryFormat:)
                           class:[MSIDWorkPlaceJoinUtil class]
                           block:(id<MSIDRequestContext>)^(id<MSIDRequestContext>_Nullable context)
    {
        NSMutableDictionary *deviceMetadata = [NSMutableDictionary new];
        [deviceMetadata setValue:@"TestDevID" forKey:@"aadDeviceIdentifier"];
        [deviceMetadata setValue:@"TestUPN" forKey:@"userPrincipalName"];
        [deviceMetadata setValue:@"TestTenantID" forKey:@"aadTenantIdentifier"];
        return deviceMetadata;
    }];

    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    
    NSArray *querySchemes = @[@"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    
    XCTAssertNotNil(application);
    
    XCTestExpectation *deviceInfoExpectation = [self expectationWithDescription:@"Get WPJMetaDataDevice info"];
    
    [application getWPJMetaDataDeviceWithParameters:nil
                                        forTenantId:@"TestTenantID"
                                    completionBlock:^(MSALWPJMetaData * _Nullable msalPJMetaDataInformation, NSError * _Nullable error)
    {
        XCTAssertNotNil(msalPJMetaDataInformation);
        XCTAssertNil(error);
        XCTAssertEqual(msalPJMetaDataInformation.extraDeviceInformation.count, 3);
        XCTAssertEqualObjects(msalPJMetaDataInformation.extraDeviceInformation[@"aadDeviceIdentifier"], @"TestDevID");
        XCTAssertEqualObjects(msalPJMetaDataInformation.extraDeviceInformation[@"userPrincipalName"], @"TestUPN");
        XCTAssertEqualObjects(msalPJMetaDataInformation.extraDeviceInformation[@"aadTenantIdentifier"], @"TestTenantID");
        [deviceInfoExpectation fulfill];
    }];
    
    [self waitForExpectations:@[deviceInfoExpectation] timeout:1];
}

- (void)testGetWPJMetaDataDeviceWithParameters_whenTenantIdNonNil_wpjMetaDatanil
{
    [MSIDTestSwizzle classMethod:@selector(getRegisteredDeviceMetadataInformation:tenantId:usePrimaryFormat:)
                           class:[MSIDWorkPlaceJoinUtil class]
                           block:(id<MSIDRequestContext>)^(id<MSIDRequestContext>_Nullable context)
    {
        return nil;
    }];

    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    
    NSArray *querySchemes = @[@"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    
    XCTAssertNotNil(application);
    
    XCTestExpectation *deviceInfoExpectation = [self expectationWithDescription:@"Get WPJMetaDataDevice info"];
    
    [application getWPJMetaDataDeviceWithParameters:nil
                                        forTenantId:@"tenantId"
                                    completionBlock:^(MSALWPJMetaData * _Nullable msalPJMetaDataInformation, NSError * _Nullable error)
    {
        XCTAssertNotNil(msalPJMetaDataInformation);
        XCTAssertNil(error);
        XCTAssertEqual(msalPJMetaDataInformation.extraDeviceInformation.count, 0);
        XCTAssertNil(msalPJMetaDataInformation.extraDeviceInformation[@"aadDeviceIdentifier"]);
        XCTAssertNil(msalPJMetaDataInformation.extraDeviceInformation[@"userPrincipalName"]);
        XCTAssertNil(msalPJMetaDataInformation.extraDeviceInformation[@"aadTenantIdentifier"]);
        [deviceInfoExpectation fulfill];
    }];
    
    [self waitForExpectations:@[deviceInfoExpectation] timeout:1];
}

#pragma mark - Get current account

- (void)testCurrentAccount_whenBrokerDisabled_shouldReturnCurrentLocalAccount
{
    [self msalStoreTokenResponseInCache];
    
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
        
    XCTestExpectation *accountsExpectation = [self expectationWithDescription:@"Accounts from device"];
        
    [application getCurrentAccountWithParameters:nil
                                 completionBlock:^(MSALAccount * _Nullable account, MSALAccount * _Nullable previousAccount, NSError * _Nullable error) {
        
        XCTAssertNil(error);
        XCTAssertNil(previousAccount);
        XCTAssertNotNil(account);
        XCTAssertEqualObjects(account.identifier, @"myuid.utid");
        [accountsExpectation fulfill];
    }];
    
    [self waitForExpectations:@[accountsExpectation] timeout:1];
}

- (void)testCurrentAccount_whenBrokerDisabled_andMultipleAccounts_shouldReturnError
{
    [self msalStoreTokenResponseInCacheWithAuthority:@"https://login.microsoftonline.com/common"uid:@"myuid"
                                                utid:@"utid"];
    [self msalStoreTokenResponseInCacheWithAuthority:@"https://example.com/common"uid:@"myuid2"
                                                utid:@"utid2"];
    
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
        
    XCTestExpectation *accountsExpectation = [self expectationWithDescription:@"Accounts from device"];
        
    [application getCurrentAccountWithParameters:nil
                                 completionBlock:^(MSALAccount * _Nullable account, MSALAccount * _Nullable previousAccount, NSError * _Nullable error) {
        
        XCTAssertNotNil(error);
        XCTAssertNil(previousAccount);
        XCTAssertNil(account);
        XCTAssertEqualObjects(error.domain, MSALErrorDomain);
        XCTAssertEqual(error.code, MSALErrorInternal);
        XCTAssertEqual([error.userInfo[MSALInternalErrorCodeKey] integerValue], MSALInternalErrorAmbiguousAccount);
        [accountsExpectation fulfill];
    }];
    
    [self waitForExpectations:@[accountsExpectation] timeout:1];
}

- (void)testCurrentAccount_whenBrokerEnabled_andSingleAccount_andNoPreviousAccount_shouldReturnCurrentAccount
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityAuto;
    
    XCTAssertEqual([application allAccounts:nil].count, 0);
    
    [MSIDTestSwizzle classMethod:@selector(canPerformRequest)
                           class:[MSIDSSOExtensionGetAccountsRequest class]
                           block:(id)^(id obj)
    {
        return YES;
    }];
      
    XCTestExpectation *expectation = [self expectationWithDescription:@"Execute request"];
    
    [MSIDTestSwizzle instanceMethod:@selector(executeRequestWithCompletion:)
                              class:[MSIDSSOExtensionGetAccountsRequest  class]
                              block:(id)^(id obj, MSIDGetAccountsRequestCompletionBlock callback)
    {
        [expectation fulfill];
        
        MSIDAccount *account2 = [MSIDAccount new];
        account2.accountIdentifier = [[MSIDAccountIdentifier alloc] initWithDisplayableId:@"user@contoso.com" homeAccountId:@"uid.tid"];
        account2.environment = @"login.windows.net";
        
        callback(@[account2], YES, nil);
    }];
    
    XCTestExpectation *accountsExpectation = [self expectationWithDescription:@"Accounts from device"];
        
    [application getCurrentAccountWithParameters:nil
                                 completionBlock:^(MSALAccount * _Nullable account, MSALAccount * _Nullable previousAccount, NSError * _Nullable error) {
        
        XCTAssertNil(error);
        XCTAssertNil(previousAccount);
        XCTAssertNotNil(account);
        XCTAssertEqualObjects(account.identifier, @"uid.tid");
        [accountsExpectation fulfill];
    }];
    
    [self waitForExpectations:@[expectation, accountsExpectation] timeout:1];
}

- (void)testCurrentAccount_whenBrokerEnabled_andSingleAccount_andPreviousAccount_shouldReturnCurrentAccount_andPreviousAccount
{
    [self msalStoreTokenResponseInCache];
    
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    
    NSArray *querySchemes = @[@"myotherscheme", @"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];
    
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityAuto;
        
    [MSIDTestSwizzle classMethod:@selector(canPerformRequest)
                           class:[MSIDSSOExtensionGetAccountsRequest class]
                           block:(id)^(id obj)
    {
        return YES;
    }];
      
    XCTestExpectation *expectation = [self expectationWithDescription:@"Execute request"];
    expectation.expectedFulfillmentCount = 2;
    
    __block NSString *b_accountIdSuffix;
    
    [MSIDTestSwizzle instanceMethod:@selector(executeRequestWithCompletion:)
                              class:[MSIDSSOExtensionGetAccountsRequest  class]
                              block:(id)^(id obj, MSIDGetAccountsRequestCompletionBlock callback)
    {
        [expectation fulfill];
        
        MSIDAccount *account2 = [MSIDAccount new];
        NSString *homeAccountId = [NSString stringWithFormat:@"myuid.utid%@", b_accountIdSuffix ?: @""];
        account2.accountIdentifier = [[MSIDAccountIdentifier alloc] initWithDisplayableId:@"user@contoso.com" homeAccountId:homeAccountId];
        account2.environment = @"login.windows.net";
        account2.username = @"user@contoso.com";
        
        callback(@[account2], YES, nil);
    }];
    
    XCTestExpectation *accountsExpectation1 = [self expectationWithDescription:@"Accounts from device call 1"];
        
    [application getCurrentAccountWithParameters:nil
                                 completionBlock:^(MSALAccount * _Nullable account, MSALAccount * _Nullable previousAccount, NSError * _Nullable error) {
        
        XCTAssertNil(error);
        XCTAssertNil(previousAccount);
        XCTAssertNotNil(account);
        XCTAssertEqualObjects(account.identifier, @"myuid.utid");
        [accountsExpectation1 fulfill];
    }];
    
    [self waitForExpectations:@[accountsExpectation1] timeout:1];
    
    b_accountIdSuffix = @".second.account";
    
    XCTestExpectation *accountsExpectation2 = [self expectationWithDescription:@"Accounts from device call 2"];
    
    // Call second time
    [application getCurrentAccountWithParameters:nil
                                 completionBlock:^(MSALAccount * _Nullable account, MSALAccount * _Nullable previousAccount, NSError * _Nullable error) {
        
        XCTAssertNil(error);
        XCTAssertNotNil(previousAccount);
        XCTAssertNotNil(account);
        XCTAssertEqualObjects(account.identifier, @"myuid.utid.second.account");
        XCTAssertEqualObjects(previousAccount.identifier, @"myuid.utid");
        [accountsExpectation2 fulfill];
    }];
    
    [self waitForExpectations:@[expectation, accountsExpectation2] timeout:1];
}

#endif

#pragma mark - loadAccountForHomeAccountId

- (void)testAccountWithHomeAccountId_whenAccountExists_shouldReturnAccountNoError
{
    [self msalStoreTokenResponseInCache];
    
    NSString *clientId = UNIT_TEST_CLIENT_ID;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:nil];
    application.tokenCache = self.tokenCacheAccessor;
    NSString *homeAccountId = @"myuid.utid";
    
    NSError *error;
    MSALAccountEnumerationParameters *parameters = [[MSALAccountEnumerationParameters alloc] initWithIdentifier:homeAccountId];
    __auto_type accounts = [application accountsForParameters:parameters error:&error];
    
    XCTAssertNil(error);
    XCTAssertNotNil(accounts);
    XCTAssertEqual([accounts count], 1);
    MSALAccount *account = accounts[0];
    XCTAssertEqualObjects(account.username, @"fakeuser@contoso.com");
    XCTAssertEqualObjects(account.environment, @"login.microsoftonline.com");
    XCTAssertEqualObjects(account.homeAccountId.identifier, @"myuid.utid");
    XCTAssertEqualObjects(account.homeAccountId.objectId, @"myuid");
    XCTAssertEqualObjects(account.homeAccountId.tenantId, @"utid");
}

- (void)testAccountWithHomeAccountId_whenAccountExistsButNotMatching_shouldReturnNoAccountNoError
{
    [self msalStoreTokenResponseInCache];
    
    NSString *clientId = UNIT_TEST_CLIENT_ID;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:nil];
    application.tokenCache = self.tokenCacheAccessor;
    NSString *homeAccountId = @"other_uid.other_utid";
    
    NSError *error;
    MSALAccountEnumerationParameters *parameters = [[MSALAccountEnumerationParameters alloc] initWithIdentifier:homeAccountId];
    __auto_type accounts = [application accountsForParameters:parameters error:&error];
    
    XCTAssertNil(error);
    XCTAssertEqual([accounts count], 0);
}

- (void)testAccountWithHomeAccountId_whenFociTokenExistsForOtherClient_andAppMetadataInCache_shouldReturnAccountNoError
{
    //store at & rt in cache with foci flag
    MSIDAADV2TokenResponse *msidResponse = [MSALTestCacheTokenResponse msalDefaultTokenResponseWithFamilyId:@"1"];
    MSIDConfiguration *configuration = [MSALTestCacheTokenResponse msalDefaultConfigurationWithAuthority:@"https://login.microsoftonline.com/common"];
    
    NSError *error = nil;
    BOOL result = [self.tokenCacheAccessor saveTokensWithConfiguration:configuration
                                                              response:msidResponse
                                                               factory:[MSIDAADV2Oauth2Factory new]
                                                               context:nil
                                                                 error:&error];
    XCTAssertTrue(result);
    XCTAssertEqual([[self.tokenCacheAccessor allTokensWithContext:nil error:nil] count], 4);
    
    NSString *clientId = @"myclient";
    
    MSIDAppMetadataCacheItem *appMetadata = [MSIDAppMetadataCacheItem new];
    appMetadata.clientId = clientId;
    appMetadata.environment = @"login.microsoftonline.com";
    appMetadata.familyId = @"1";

    [self.tokenCacheAccessor updateAppMetadataWithFamilyId:@"1" clientId:clientId authority:configuration.authority context:nil error:nil];

    // Retrieve cache for a different clientId
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[@"msauth.myclient"] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"myclient"];
    
    NSError *appError = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:&appError];
    XCTAssertNil(appError);
    application.tokenCache = self.tokenCacheAccessor;
    
    NSString *homeAccountId = @"myuid.utid";
    MSALAccountEnumerationParameters *parameters = [[MSALAccountEnumerationParameters alloc] initWithIdentifier:homeAccountId];
    __auto_type accounts = [application accountsForParameters:parameters error:&error];
    
    XCTAssertNil(error);
    XCTAssertNotNil(accounts);
    XCTAssertTrue([accounts count]);
}

#pragma mark - loadAccountForUsername

- (void)testAccountWithUsername_whenAccountExists_shouldReturnAccountNoError
{
    [self msalStoreTokenResponseInCache];
    
    NSString *clientId = UNIT_TEST_CLIENT_ID;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:nil];
    application.tokenCache = self.tokenCacheAccessor;
    
    NSError *error;
    __auto_type account = [application accountForUsername:@"fakeuser@contoso.com" error:&error];
    
    XCTAssertNil(error);
    XCTAssertNotNil(account);
    XCTAssertEqualObjects(account.username, @"fakeuser@contoso.com");
    XCTAssertEqualObjects(account.environment, @"login.microsoftonline.com");
    XCTAssertEqualObjects(account.homeAccountId.identifier, @"myuid.utid");
    XCTAssertEqualObjects(account.homeAccountId.objectId, @"myuid");
    XCTAssertEqualObjects(account.homeAccountId.tenantId, @"utid");
}

- (void)testAccountWithUsername_whenAccountExistsButNotMatching_shouldReturnNoAccountNoError
{
    [self msalStoreTokenResponseInCache];
    
    NSString *clientId = UNIT_TEST_CLIENT_ID;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:nil];
    application.tokenCache = self.tokenCacheAccessor;
    
    NSError *error;
    __auto_type account = [application accountForUsername:@"nonexisting@contoso.com" error:&error];
    
    XCTAssertNil(error);
    XCTAssertNil(account);
}

- (void)testAccountWithUsername_whenFociTokenExistsForOtherClient_andNoAppMetadataInCache_shouldReturnAccountNoError
{
    //store at & rt in cache with foci flag
    MSIDAADV2TokenResponse *msidResponse = [MSALTestCacheTokenResponse msalDefaultTokenResponseWithFamilyId:@"1"];
    MSIDConfiguration *configuration = [MSALTestCacheTokenResponse msalDefaultConfigurationWithAuthority:@"https://login.microsoftonline.com/common"];
    
    NSError *error = nil;
    BOOL result = [self.tokenCacheAccessor saveTokensWithConfiguration:configuration
                                                              response:msidResponse
                                                               factory:[MSIDAADV2Oauth2Factory new]
                                                               context:nil
                                                                 error:&error];
    XCTAssertTrue(result);
    XCTAssertEqual([[self.tokenCacheAccessor allTokensWithContext:nil error:nil] count], 4);
    
    // Retrieve cache for a different clientId
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[@"msauth.myclient"] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"myclient"];
    
    NSString *clientId = @"myclient";
    NSError *appError = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:&appError];
    XCTAssertNil(appError);
    application.tokenCache = self.tokenCacheAccessor;
    
    __auto_type account = [application accountForUsername:@"fakeuser@contoso.com" error:&error];
    
    XCTAssertNil(error);
    XCTAssertNotNil(account);
}

- (void)testFetchAccountWithEmptyUsername_shouldReturnError
{
    [self msalStoreTokenResponseInCache];
    
    NSString *clientId = UNIT_TEST_CLIENT_ID;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:nil];
    application.tokenCache = self.tokenCacheAccessor;
    
    NSError *error;
    __auto_type account = [application accountForUsername:@"" error:&error];
    XCTAssertNotNil(error);
    XCTAssertNil(account);
}

- (void)testFetchAccountWithNilUsername_shouldReturnError
{
    [self msalStoreTokenResponseInCache];
    
    NSString *clientId = UNIT_TEST_CLIENT_ID;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:nil];
    application.tokenCache = self.tokenCacheAccessor;
    
    NSString *username = nil;
    
    NSError *error;
    __auto_type account = [application accountForUsername:username error:&error];
    XCTAssertNotNil(error);
    XCTAssertNil(account);
}

- (void)testFetchAccountWithNilUsernameAndNilErrorPointer_shouldNotCrash
{
    [self msalStoreTokenResponseInCache];
    
    NSString *clientId = UNIT_TEST_CLIENT_ID;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:clientId error:nil];
    application.tokenCache = self.tokenCacheAccessor;
    
    NSString *username = nil;
    
    __auto_type account = [application accountForUsername:username error:nil];
    XCTAssertNil(account);
}


#pragma mark - removeAccount

- (void)testRemoveAccount_whenAccountExists_shouldRemoveAccount
{
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    application.tokenCache = self.tokenCacheAccessor;
    
    // Make sure no users are showing up in the cache
    XCTAssertEqual([application allAccounts:nil].count, 0);
    
    [self msalStoreTokenResponseInCache];
    
    // Make sure that the user is properly showing up in the cache
    XCTAssertEqual([application allAccounts:nil].count, 1);
    
    MSIDAccount *account = [[MSIDAADV2Oauth2Factory new] accountFromResponse:[self msalDefaultTokenResponse]
                                                               configuration:[self msalDefaultConfiguration]];
    MSALAccount *msalAccount = [[MSALAccount alloc] initWithMSIDAccount:account createTenantProfile:NO];
    
    XCTAssertEqualObjects([application allAccounts:nil][0], msalAccount);
    
    NSError *error;
    BOOL result = [application removeAccount:msalAccount error:&error];
    
    XCTAssertTrue(result);
    XCTAssertNil(error);
    
    // Make sure the user is now gone
    XCTAssertEqual([application allAccounts:nil].count, 0);
    
    // Account metadata should mark account as signed out
    MSIDAccountMetadataState signInState = [self.accountMetadataCache signInStateForHomeAccountId:@"myuid.utid" clientId:UNIT_TEST_CLIENT_ID context:nil error:&error];
    XCTAssertNil(error);
    XCTAssertEqual(signInState, MSIDAccountMetadataStateSignedOut);
}

- (void)testRemoveAccount_whenAccountExists_andIsFociClient_shouldRemoveAccount_andMarkClientNonFoci
{
    // 1. Save response for a different clientId
    NSString *authorityUrl = @"https://login.microsoftonline.com/utid";
    
    MSIDAADV2TokenResponse *msidResponse = [MSALTestCacheTokenResponse msalDefaultTokenResponseWithFamilyId:@"1"];
    MSIDConfiguration *configuration = [MSALTestCacheTokenResponse msalDefaultConfigurationWithAuthority:authorityUrl];

    BOOL result = [self.tokenCacheAccessor saveTokensWithConfiguration:configuration
                                                              response:msidResponse
                                                               factory:[MSIDAADV2Oauth2Factory new]
                                                               context:nil
                                                                 error:nil];

    XCTAssertTrue(result);
    XCTAssertEqual([[self.tokenCacheAccessor allTokensWithContext:nil error:nil] count], 4);

    // 2. Create PublicClientApplication for a different app
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[@"msauth.myclient"] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"myclient"];

    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:@"myclient" error:nil];
    application.tokenCache = self.tokenCacheAccessor;
    [self.tokenCacheAccessor updateAppMetadataWithFamilyId:@"1" clientId:@"myclient" authority:configuration.authority context:nil error:nil];

    MSIDAuthority *authority = [authorityUrl aadAuthority];

    configuration = [[MSIDConfiguration alloc] initWithAuthority:authority
                                                     redirectUri:UNIT_TEST_DEFAULT_REDIRECT_URI
                                                        clientId:@"myclient"
                                                          target:@"fakescope1 fakescope2"];

    MSIDAccount *account = [[MSIDAADV2Oauth2Factory new] accountFromResponse:msidResponse
                                                               configuration:configuration];
    MSALAccount *msalAccount = [[MSALAccount alloc] initWithMSIDAccount:account createTenantProfile:NO];

    XCTAssertEqualObjects([application allAccounts:nil][0], msalAccount);

    // 3. Remove account
    NSError *error = nil;
    result = [application removeAccount:msalAccount error:&error];

    XCTAssertTrue(result);
    XCTAssertNil(error);

    // 4. Make sure the account is now gone
    XCTAssertEqual([application allAccounts:nil].count, 0);

    // 5. Make sure account and FOCI tokens are still in cache
    MSIDAccount *cachedAccount = [self.tokenCacheAccessor getAccountForIdentifier:account.accountIdentifier authority:authority realmHint:nil accountHomeTenantId:nil accountSelectionLog:nil context:nil error:nil];
    XCTAssertNotNil(cachedAccount);

    MSIDRefreshToken *fociToken = [self.tokenCacheAccessor getRefreshTokenWithAccount:account.accountIdentifier familyId:@"1" configuration:configuration context:nil error:nil];
    XCTAssertNotNil(fociToken);

    MSIDRefreshToken *mrrtToken = [self.tokenCacheAccessor getRefreshTokenWithAccount:account.accountIdentifier familyId:nil configuration:configuration context:nil error:nil];
    XCTAssertNil(mrrtToken);

    [self msalAddDiscoveryResponse:authorityUrl appendDefaultHeaders:YES];

    // 5. Try to acquire token silently, expecting to get interaction required back
    // That means FOCI wasn't used by the app although present
    XCTestExpectation *expectation = [self expectationWithDescription:@"Acquire token silent"];

    MSALSilentTokenParameters *params = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"fakescope1"] account:msalAccount];
    
    [application acquireTokenSilentWithParameters:params
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error) {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        XCTAssertEqual(error.code, MSALErrorInteractionRequired);
        [expectation fulfill];
    }];

    [self waitForExpectationsWithTimeout:1.0 handler:nil];
}

#endif

#if TARGET_OS_IPHONE

- (void)testRemove_whenUserDontExist_shouldReturnTrueWithNoError
{
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"1.1234-5678-90abcdefg" objectId:@"1" tenantId:@"1234-5678-90abcdefg"];
    
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"user@contoso.com"
                                                   homeAccountId:accountId
                                                     environment:@"login.microsoftonline.com"
                                                  tenantProfiles:nil];
    
    NSError *error;
    BOOL result = [application removeAccount:account error:&error];
    
    XCTAssertTrue(result);
    XCTAssertNil(error);
}

#endif

- (void)testRemoveUser_whenKeychainError_shouldReturnNoWithError
{
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"uid.utid" objectId:@"uid" tenantId:@"utid"];
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:nil homeAccountId:accountId environment:@"contoso.com" tenantProfiles:nil];
    
    [MSIDTestSwizzle instanceMethod:@selector(clearCacheForAccount:authority:clientId:familyId:clearAccounts:context:error:)
                              class:[MSIDDefaultTokenCacheAccessor class]
                              block:(id)^(id obj, id account, MSIDAuthority *authority, NSString *clientId, NSString *familyId, BOOL clearAccounts, id<MSIDRequestContext> ctx, NSError **error)
     {
         (void)authority;
         (void)account;
         (void)clientId;
         
         *error = MSIDCreateError(NSOSStatusErrorDomain, -34018, nil, nil, nil, nil, nil, nil, YES);
         
         return NO;
     }];
    
    NSError *error;
    BOOL result = [application removeAccount:account error:&error];
    
    XCTAssertFalse(result);
    XCTAssertNotNil(error);
    XCTAssertEqualObjects(error.domain, NSOSStatusErrorDomain);
}

#pragma mark - Signout

- (void)testSignoutWithAccount_whenNilAccount_shouldReturnError
{
    MSALAccount *account = nil;
    
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    MSALWebviewParameters *webParams = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    MSALSignoutParameters *parameters = [[MSALSignoutParameters alloc] initWithWebviewParameters:webParams];
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Signout"];
    
    [application signoutWithAccount:account
                  signoutParameters:parameters completionBlock:^(BOOL success, NSError * _Nullable error) {
        
        XCTAssertFalse(success);
        XCTAssertNotNil(error);
        XCTAssertEqualObjects(error.domain, MSALErrorDomain);
        XCTAssertEqual(error.code, MSALErrorInternal);
        XCTAssertEqual([error.userInfo[MSALInternalErrorCodeKey] integerValue], MSALInternalErrorInvalidParameter);
        [expectation fulfill];
    }];
    
    [self waitForExpectations:@[expectation] timeout:1];
}

#if TARGET_OS_IPHONE

- (void)testSignoutWithAccount_whenNonNilaccount_andSignoutFromBrowserFalse_andBrokerDisabled_shouldRemoveAccountLocallyOnly
{
    [self msalStoreTokenResponseInCache];
    
    MSIDAccount *account = [[MSIDAADV2Oauth2Factory new] accountFromResponse:[self msalDefaultTokenResponse]
                                                               configuration:[self msalDefaultConfiguration]];
    MSALAccount *msalAccount = [[MSALAccount alloc] initWithMSIDAccount:account createTenantProfile:NO];
        
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    MSALWebviewParameters *webParams = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    MSALSignoutParameters *parameters = [[MSALSignoutParameters alloc] initWithWebviewParameters:webParams];
    parameters.signoutFromBrowser = NO;
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
    
    XCTAssertEqual([application allAccounts:nil].count, 1);
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Signout"];
    
    [application signoutWithAccount:msalAccount
                  signoutParameters:parameters completionBlock:^(BOOL success, NSError * _Nullable error) {
        
        XCTAssertTrue(success);
        XCTAssertNil(error);

        XCTAssertEqual([application allAccounts:nil].count, 0);
        [expectation fulfill];
    }];
    
    [self waitForExpectations:@[expectation] timeout:1];
}

- (void)testSignoutWithAccount_whenSignoutFromBrowserFalse_andNilWebViewParameters_shouldremoveAccount
{
    [self msalStoreTokenResponseInCache];
    
    MSIDAccount *account = [[MSIDAADV2Oauth2Factory new] accountFromResponse:[self msalDefaultTokenResponse]
                                                               configuration:[self msalDefaultConfiguration]];
    MSALAccount *msalAccount = [[MSALAccount alloc] initWithMSIDAccount:account createTenantProfile:NO];
        
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    MSALSignoutParameters *parameters = [MSALSignoutParameters new];
    parameters.signoutFromBrowser = NO;
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
    
    XCTAssertEqual([application allAccounts:nil].count, 1);
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Signout"];
    
    [application signoutWithAccount:msalAccount
                  signoutParameters:parameters completionBlock:^(BOOL success, NSError * _Nullable error) {
        
        XCTAssertTrue(success);
        XCTAssertNil(error);

        XCTAssertEqual([application allAccounts:nil].count, 0);
        [expectation fulfill];
    }];
    
    [self waitForExpectations:@[expectation] timeout:1];
}

- (void)testSignoutWithAccount_whenSignoutFromBrowserTrue_andNilWebViewParameters_shouldFailWithError_andNotRemoveAccount
{
    [self msalStoreTokenResponseInCache];
    
    MSIDAccount *account = [[MSIDAADV2Oauth2Factory new] accountFromResponse:[self msalDefaultTokenResponse]
                                                               configuration:[self msalDefaultConfiguration]];
    MSALAccount *msalAccount = [[MSALAccount alloc] initWithMSIDAccount:account createTenantProfile:NO];
        
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    MSALSignoutParameters *parameters = [MSALSignoutParameters new];
    parameters.signoutFromBrowser = YES;
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
    
    XCTAssertEqual([application allAccounts:nil].count, 1);
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Signout"];
    
    [application signoutWithAccount:msalAccount
                  signoutParameters:parameters completionBlock:^(BOOL success, NSError * _Nullable error) {
        
        XCTAssertFalse(success);
        XCTAssertNotNil(error);
        XCTAssertEqual(error.code, MSALErrorInternal);
        XCTAssertEqual([error.userInfo[MSALInternalErrorCodeKey] integerValue], MSALInternalErrorInvalidParameter);

        XCTAssertEqual([application allAccounts:nil].count, 1);
        [expectation fulfill];
    }];
    
    [self waitForExpectations:@[expectation] timeout:1];
}

- (void)testSignoutWithAccount_whenNonNilAccount_andSignoutFromBrowserTrue_andBrokerDisabled_shouldRemoveAccountFromBrowser
{
    [self msalStoreTokenResponseInCache];
    [self msalStoreSecondAppTokenResponseInCache];
    
    MSIDAccount *account = [[MSIDAADV2Oauth2Factory new] accountFromResponse:[self msalDefaultTokenResponse]
                                                               configuration:[self msalDefaultConfiguration]];
    MSALAccount *msalAccount = [[MSALAccount alloc] initWithMSIDAccount:account createTenantProfile:NO];
        
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    MSALPublicClientApplication *secondApplication = [self createSecondTestAppWithAuthority:authority];
    XCTAssertNotNil(secondApplication);
    
    MSALWebviewParameters *webParams = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    MSALSignoutParameters *parameters = [[MSALSignoutParameters alloc] initWithWebviewParameters:webParams];
    parameters.signoutFromBrowser = YES;
    parameters.extraQueryParameters = @{@"key1": @"value1"};
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
    
    XCTAssertEqual([application allAccounts:nil].count, 1);
    XCTAssertEqual([secondApplication allAccounts:nil].count, 1);
    
    [MSIDTestSwizzle instanceMethod:@selector(executeRequestWithCompletion:)
                             class:[MSIDSignoutController class]
                             block:(id)^(MSIDSignoutController *obj, MSIDSignoutRequestCompletionBlock completionBlock)
    {
        XCTAssertTrue([obj isKindOfClass:[MSIDSignoutController class]]);
        
        MSIDInteractiveRequestParameters *params = [obj parameters];
        XCTAssertNotNil(params);
        
        XCTAssertEqualObjects(params.accountIdentifier.displayableId, @"fakeuser@contoso.com");
        XCTAssertEqualObjects(params.accountIdentifier.homeAccountId, @"myuid.utid");
        XCTAssertEqualObjects(params.extraURLQueryParameters[@"key1"], @"value1");
        
        XCTAssertEqualObjects(params.authority.url.absoluteString, @"https://login.microsoftonline.com/common");
        XCTAssertEqualObjects(params.clientId, UNIT_TEST_CLIENT_ID);
        
        XCTAssertNotNil(params.correlationId);
        
        completionBlock(YES, nil);
    }];
    
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Signout"];
    
    [application signoutWithAccount:msalAccount
                  signoutParameters:parameters completionBlock:^(BOOL success, NSError * _Nullable error) {
        
        XCTAssertTrue(success);
        XCTAssertNil(error);

        XCTAssertEqual([application allAccounts:nil].count, 0);
        XCTAssertEqual([secondApplication allAccounts:nil].count, 1);
        
        MSALAccountEnumerationParameters *accountEnumerationOptions = [MSALAccountEnumerationParameters new];
        accountEnumerationOptions.returnOnlySignedInAccounts = NO;
        
        NSArray *firstAppSignedOutAccounts = [application accountsForParameters:accountEnumerationOptions error:nil];
        XCTAssertEqual([firstAppSignedOutAccounts count], 1);
        
        NSArray *secondAppSignedOutAccounts = [application accountsForParameters:accountEnumerationOptions error:nil];
        XCTAssertEqual([secondAppSignedOutAccounts count], 1);
        
        [expectation fulfill];
    }];
    
    [self waitForExpectations:@[expectation] timeout:1];
}

- (void)testSignoutWithAccount_whenNonNilAccount_andWipeAccountTrue_andBrokerDisabled_shouldWipeAccount
{
    // Save default response
    [self msalStoreTokenResponseInCache];
    
    // Save tokens for the same account for a different client
    [self msalStoreSecondAppTokenResponseInCache];
    
    MSIDAccount *account = [[MSIDAADV2Oauth2Factory new] accountFromResponse:[self msalDefaultTokenResponse]
                                                               configuration:[self msalDefaultConfiguration]];
    MSALAccount *msalAccount = [[MSALAccount alloc] initWithMSIDAccount:account createTenantProfile:NO];
        
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    MSALPublicClientApplication *secondApplication = [self createSecondTestAppWithAuthority:authority];
    XCTAssertNotNil(secondApplication);
    
    MSALWebviewParameters *webParams = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    MSALSignoutParameters *parameters = [[MSALSignoutParameters alloc] initWithWebviewParameters:webParams];
    parameters.wipeAccount = YES;
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
    
    XCTAssertEqual([application allAccounts:nil].count, 1);
    XCTAssertEqual([secondApplication allAccounts:nil].count, 1);
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Signout"];
    
    [application signoutWithAccount:msalAccount
                  signoutParameters:parameters completionBlock:^(BOOL success, NSError * _Nullable error) {
        
        XCTAssertTrue(success);
        XCTAssertNil(error);

        XCTAssertEqual([application allAccounts:nil].count, 0);
        XCTAssertEqual([secondApplication allAccounts:nil].count, 0);
        
        MSALAccountEnumerationParameters *accountEnumerationOptions = [MSALAccountEnumerationParameters new];
        accountEnumerationOptions.returnOnlySignedInAccounts = NO;
        
        NSArray *firstAppSignedOutAccounts = [application accountsForParameters:accountEnumerationOptions error:nil];
        XCTAssertEqual([firstAppSignedOutAccounts count], 0);
        
        NSArray *secondAppSignedOutAccounts = [application accountsForParameters:accountEnumerationOptions error:nil];
        XCTAssertEqual([secondAppSignedOutAccounts count], 0);
        
        [expectation fulfill];
    }];
    
    [self waitForExpectations:@[expectation] timeout:1];
}

- (void)testSignoutWithAccount_whenNonNilAccount_andWipeAllAccountsTrue_andBrokerDisabled_shouldWipeAllAccounts
{
    // Save default response
    [self msalStoreTokenResponseInCache];
    
    // Save tokens for the same account for a different client
    [self msalStoreSecondAppTokenResponseInCache];
    
    MSIDAccount *account = [[MSIDAADV2Oauth2Factory new] accountFromResponse:[self msalDefaultTokenResponse]
                                                               configuration:[self msalDefaultConfiguration]];
    MSALAccount *msalAccount = [[MSALAccount alloc] initWithMSIDAccount:account createTenantProfile:NO];
        
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    MSALPublicClientApplication *secondApplication = [self createSecondTestAppWithAuthority:authority];
    XCTAssertNotNil(secondApplication);
    
    MSALWebviewParameters *webParams = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    MSALSignoutParameters *parameters = [[MSALSignoutParameters alloc] initWithWebviewParameters:webParams];
    parameters.wipeCacheForAllAccounts = YES;
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
    
    XCTAssertEqual([application allAccounts:nil].count, 1);
    XCTAssertEqual([secondApplication allAccounts:nil].count, 1);
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Signout"];
    
    [application signoutWithAccount:msalAccount
                  signoutParameters:parameters completionBlock:^(BOOL success, NSError * _Nullable error) {
        
        XCTAssertTrue(success);
        XCTAssertNil(error);

        // All accounts from all clients were wiped
        XCTAssertEqual([application allAccounts:nil].count, 0);
        XCTAssertEqual([secondApplication allAccounts:nil].count, 0);
        
        MSALAccountEnumerationParameters *accountEnumerationOptions = [MSALAccountEnumerationParameters new];
        accountEnumerationOptions.returnOnlySignedInAccounts = NO;
        
        // All accounts from all clients were wiped
        NSArray *firstAppSignedOutAccounts = [application accountsForParameters:accountEnumerationOptions error:nil];
        XCTAssertEqual([firstAppSignedOutAccounts count], 0);
        
        // All accounts from all clients were wiped
        NSArray *secondAppSignedOutAccounts = [application accountsForParameters:accountEnumerationOptions error:nil];
        XCTAssertEqual([secondAppSignedOutAccounts count], 0);
        
        [expectation fulfill];
    }];
    
    [self waitForExpectations:@[expectation] timeout:1];
}

#endif

- (void)testSignoutWithAccount_whenNonNilaccount_andWipeAllAccountsTrue_andBrokerDisabled_shouldWipeAllAdditionalPartnerLocations
{
    [self msalStoreTokenResponseInCache];
    
    MSIDAccount *account = [[MSIDAADV2Oauth2Factory new] accountFromResponse:[self msalDefaultTokenResponse]
                                                               configuration:[self msalDefaultConfiguration]];
    MSALAccount *msalAccount = [[MSALAccount alloc] initWithMSIDAccount:account createTenantProfile:NO];
        
    NSError *error = nil;
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                                    error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    [MSIDTestSwizzle classMethod:@selector(additionalPartnerLocations)
                              class:[MSALWipeCacheForAllAccountsConfig class]
                              block:(id)^(void)
     {
        return @{
            @"Microsoft Office Test" : @{(id)kSecAttrAccount : @"test-account-office",
                                      (id)kSecAttrLabel : @"test-label-office",
                                    (id)kSecAttrService : @"test-service-office"},

            @"Microsoft Teams Test" : @{(id)kSecAttrAccount : @"test-account-teams",
                                     (id)kSecAttrLabel : @"test-label-teams",
                                   (id)kSecAttrService : @"test-service-teams"}
        };
     }];
    
#if !TARGET_OS_IPHONE
    NSMutableArray<MSALAccount *> *accounts = [[NSMutableArray alloc] initWithArray:@[msalAccount]];
    //swizzle interactive method - MacOS test app doesn't have entitlements that support keychain access group.
    //adding a host app that has valid entitlements would also require enabling code-signing, which could break CI/CD check
    //So at the moment, the best approach is to swizzle keychain access APIs
    [MSIDTestSwizzle instanceMethod:@selector(allAccounts:)
                              class:[MSALAccountsProvider class]
                              block:(id)^(void)
     {
        return accounts;
     }];
    [MSIDTestSwizzle instanceMethod:@selector(removeCredentialsWithQuery:context:error:)
                              class:[MSIDAccountCredentialCache class]
                              block:(id)^(void)
     {
        [accounts removeAllObjects];
        return YES;
     }];
    [MSIDTestSwizzle instanceMethod:@selector(updateSignInStateForHomeAccountId:clientId:state:context:error:)
                              class:[MSIDAccountMetadataCacheAccessor class]
                              block:(id)^(void)
     {
        return YES;
     }];
    [MSIDTestSwizzle instanceMethod:@selector(clearWithContext:error:)
                              class:[MSIDKeychainTokenCache class]
                              block:(id)^(void)
     {
        return YES;
     }];
    [MSIDTestSwizzle instanceMethod:@selector(getDataWithAttributes:context:error:)
                              class:[MSIDMacACLKeychainAccessor class]
                              block:(id)^(void)
     {
        // Returned data is not important in this case
        return nil;
     }];
    [MSIDTestSwizzle instanceMethod:@selector(removeItemWithAttributes:context:error:)
                              class:[MSIDMacACLKeychainAccessor class]
                              block:(id)^(void)
     {
        return YES;
     }];
#endif
    
    MSALWebviewParameters *webParams = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    MSALSignoutParameters *parameters = [[MSALSignoutParameters alloc] initWithWebviewParameters:webParams];
    parameters.wipeCacheForAllAccounts = YES;
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
    
    XCTAssertEqual([application allAccounts:nil].count, 1);
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Signout"];
    
    [application signoutWithAccount:msalAccount
                  signoutParameters:parameters completionBlock:^(BOOL success, NSError * _Nullable error) {
        
        XCTAssertTrue(success);
        XCTAssertNil(error);

        XCTAssertEqual([application allAccounts:nil].count, 0);
        [expectation fulfill];
    }];
    
    [self waitForExpectations:@[expectation] timeout:1];
}

- (void)testInitWithConfiguration_WhenBypassRedirectURIIsDefault_ShouldBlockInvalidURI
{
    MSALPublicClientApplicationConfig *pcaConfig = [[MSALPublicClientApplicationConfig alloc] initWithClientId:@"test_client_id"
                                                                                                   redirectUri:@"invalid_uri"
                                                                                                     authority:nil];
    NSError *error;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:pcaConfig error:&error];
    XCTAssertTrue(error);
    XCTAssertNil(application);
}

- (void)testInitWithConfiguration_WhenBypassRedirectURIIsDYes_ShouldAllowInvalidURI
{
    MSALPublicClientApplicationConfig *pcaConfig = [[MSALPublicClientApplicationConfig alloc] initWithClientId:@"test_client_id"
                                                                                                   redirectUri:@"invalid_uri"
                                                                                                     authority:nil];
    pcaConfig.bypassRedirectURIValidation = YES;
    NSError *error;
    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:pcaConfig error:&error];
    XCTAssertTrue(application);
    XCTAssertNil(error);
}

#pragma mark - Broker Availability

- (void)testIsCompatibleAADBrokerAvailable_whenUniversalLinkRedirectUri_andOldBrokerPresent_shouldReturnNo
{
#if TARGET_OS_IPHONE
    MSIDApplicationTestUtil.canOpenURLSchemes = @[@"msauthv2"];
    
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:@"https://abc.com"
                                                                                                  authority:authority];
    config.bypassRedirectURIValidation = true; //To check with Jason
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    XCTAssertFalse([application isCompatibleAADBrokerAvailable]);
#endif
}

- (void)testIsCompatibleAADBrokerAvailable_whenUniversalLinkRedirectUri_andNewBrokerPresent_shouldReturnNo
{
#if TARGET_OS_IPHONE
    MSIDApplicationTestUtil.canOpenURLSchemes = @[@"msauthv2", @"msauthv3"];
    
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:@"https://abc.com"
                                                                                                  authority:authority];
    config.bypassRedirectURIValidation = true; //To check with Jason
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    XCTAssertTrue([application isCompatibleAADBrokerAvailable]);
#endif
}

- (void)testIsCompatibleAADBrokerAvailable_whenMacOS_shouldReturnNo
{
#if !TARGET_OS_IPHONE
    __auto_type authority = [@"https://login.microsoftonline.com/common" msalAuthority];
    
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:nil
                                                                                                  authority:authority];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithConfiguration:config
                                                                                   error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    XCTAssertFalse([application isCompatibleAADBrokerAvailable]);
#endif
}

#pragma mark - Broker Availability

#pragma mark - Helpers

- (MSALPublicClientApplication *)createSecondTestAppWithAuthority:(MSALAuthority *)authority
{
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[@"msauth.mycustom.redirect"] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideBundleId:@"mycustom.redirect://bundle_id"];
    
    NSArray *schemes = @[@"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:schemes forKey:@"LSApplicationQueriesSchemes"];
    
    MSALPublicClientApplicationConfig *secondAppConfig = [[MSALPublicClientApplicationConfig alloc] initWithClientId:@"second_clientId"
                                                                                                         redirectUri:nil
                                                                                                           authority:authority];
    
    NSError *error = nil;
    MSALPublicClientApplication *secondApplication = [[MSALPublicClientApplication alloc] initWithConfiguration:secondAppConfig error:&error];
    
    XCTAssertNotNil(secondApplication);
    XCTAssertNil(error);
    
    return secondApplication;
}

- (void)msalStoreTokenResponseInCacheWithAuthority:(NSString *)authorityString
                                               uid:(NSString *)uid
                                              utid:(NSString *)utid
{
    NSError *error = nil;
    BOOL result = [MSALTestCacheTokenResponse msalStoreTokenResponseInCacheWithAuthority:authorityString
                                                                                     uid:uid
                                                                                    utid:utid
                                                                      tokenCacheAccessor:self.tokenCacheAccessor
                                                                                   error:&error];
    XCTAssertTrue(result);
    XCTAssertNil(error);
}

- (void)msalStoreTokenResponseInCache
{
    [self msalStoreTokenResponseInCacheWithAuthority:@"https://login.microsoftonline.com/common" uid:@"myuid" utid:@"utid"];
}

- (void)msalStoreSecondAppTokenResponseInCache
{
    // Save tokens for the same account for a different client
    MSIDAADV2TokenResponse *msidResponse = [MSALTestCacheTokenResponse msalDefaultTokenResponseWithFamilyId:nil];
    MSIDConfiguration *configuration = [MSALTestCacheTokenResponse msalDefaultConfigurationWithAuthority:@"https://login.microsoftonline.com/common"];
    configuration.clientId = @"second_clientId";
    
    [self.tokenCacheAccessor saveTokensWithConfiguration:configuration
                                                response:msidResponse
                                                 factory:[MSIDAADV2Oauth2Factory new]
                                                 context:nil
                                                   error:nil];
}

- (void)msalAddDiscoveryResponse
{
    [self msalAddDiscoveryResponse:@"https://login.microsoftonline.com/common" appendDefaultHeaders:NO];
}

- (void)msalAddDiscoveryResponse:(NSString *)authority appendDefaultHeaders:(BOOL)appendDefaultHeaders
{
    __auto_type httpResponse = [[NSHTTPURLResponse alloc] initWithURL:[NSURL new] statusCode:200 HTTPVersion:nil headerFields:nil];
    __auto_type requestUrlString = [NSString stringWithFormat:@"https://login.microsoftonline.com/common/discovery/instance?api-version=1.1&authorization_endpoint=%@%%2Foauth2%%2Fv2.0%%2Fauthorize", authority.msidWWWFormURLEncode];
    __auto_type requestUrl = [requestUrlString msidUrl];
    MSIDTestURLResponse *response = [MSIDTestURLResponse request:requestUrl
                                                         reponse:httpResponse];
    NSMutableDictionary *headers = [[MSIDDeviceId deviceId] mutableCopy];
    
    if (appendDefaultHeaders)
    {
        [headers addEntriesFromDictionary:[MSIDTestURLResponse msidDefaultRequestHeaders]];
    }
    
    headers[@"Accept"] = @"application/json";
    headers[kMSIDPKeyAuthHeader] = @"1.0";
    response->_requestHeaders = headers;
    
    NSString *endpoint = [NSString stringWithFormat:@"%@/v2.0/.well-known/openid-configuration", authority];
    
    __auto_type responseJson = @{
                                 @"tenant_discovery_endpoint" : endpoint,
                                 @"metadata" : @[
                                         @{
                                             @"preferred_network" : @"login.microsoftonline.com",
                                             @"preferred_cache" : @"login.windows.net",
                                             @"aliases" : @[@"login.microsoftonline.com", @"login.windows.net"]
                                             }
                                         ]
                                 };
    [response setResponseJSON:responseJson];
    [MSIDTestURLSession addResponse:response];
}

- (MSIDAADV2TokenResponse *)msalDefaultTokenResponse
{
    return [self msalDefaultTokenResponseWithAuthority:@"https://login.microsoftonline.com/common"];
}

- (MSIDAADV2TokenResponse *)msalDefaultTokenResponseWithAuthority:(NSString *)authorityString
{
    return [MSALTestCacheTokenResponse msalDefaultTokenResponseWithFamilyId:nil];
}

- (MSIDConfiguration *)msalDefaultConfiguration
{
    MSIDAuthority *authority = [@"https://login.microsoftonline.com/common" aadAuthority];
    
    return [[MSIDConfiguration alloc] initWithAuthority:authority
                                            redirectUri:UNIT_TEST_DEFAULT_REDIRECT_URI
                                               clientId:UNIT_TEST_CLIENT_ID
                                                 target:@"fakescope1 fakescope2"];
}

#pragma mark - Get device token

- (void)testGetDeviceTokenWithParameters_whenNilParameters_shouldReturnError
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];

    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    XCTAssertNotNil(application);

    XCTestExpectation *expectation = [self expectationWithDescription:@"Get device token"];
    MSALDeviceTokenParameters *nilParams = nil;
    [application getDeviceTokenWithParameters:nilParams
                              completionBlock:^(MSALDeviceTokenResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        XCTAssertEqualObjects(error.domain, MSALErrorDomain);
        XCTAssertEqual(error.code, MSALErrorInternal);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1];
}

- (void)testGetDeviceTokenWithParameters_whenDeviceInfoProviderReturnsError_shouldReturnError
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];

    NSArray *querySchemes = @[@"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];

    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    XCTAssertNotNil(application);

    MSALDeviceTokenParameters *parameters = [[MSALDeviceTokenParameters alloc] initWithResource:@"https://resource.contoso.com"
                                                                                         scopes:nil
                                                                                    forTenantId:@"TestTenantID"];
    XCTAssertNotNil(parameters);

    XCTestExpectation *providerExpectation = [self expectationWithDescription:@"Device info provider called"];

    [MSIDTestSwizzle instanceMethod:@selector(deviceTokenWithRequestParameters:deviceTokenParameters:completionBlock:)
                              class:[MSALDeviceInfoProvider class]
                              block:(id)^(id obj, MSIDRequestParameters *requestParams, MSALDeviceTokenParameters *deviceParams, MSIDRequestCompletionBlock callback)
    {
        [providerExpectation fulfill];
        NSError *internalError = MSIDCreateError(MSIDErrorDomain, MSIDErrorWorkplaceJoinRequired, @"No device registration found.", nil, nil, nil, nil, nil, YES);
        callback(nil, internalError);
    }];

    XCTestExpectation *completionExpectation = [self expectationWithDescription:@"Get device token completion"];

    [application getDeviceTokenWithParameters:parameters
                              completionBlock:^(MSALDeviceTokenResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        [completionExpectation fulfill];
    }];

    [self waitForExpectations:@[providerExpectation, completionExpectation] timeout:1];
}

- (void)testGetDeviceTokenWithParameters_whenDeviceInfoProviderReturnsResult_shouldReturnResult
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];

    NSArray *querySchemes = @[@"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];

    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    XCTAssertNotNil(application);

    MSALDeviceTokenParameters *parameters = [[MSALDeviceTokenParameters alloc] initWithResource:@"https://resource.contoso.com"
                                                                                         scopes:nil
                                                                                    forTenantId:@"TestTenantID"];
    XCTAssertNotNil(parameters);

    MSALDeviceTokenResult *mockDeviceTokenResult = [[MSALDeviceTokenResult alloc] initWithAccessToken:@"device_access_token"
                                                                                    deviceInformation:@"device_info_jwt"
                                                                                            expiresOn:[NSDate date]
                                                                                               scopes:@[@"scope1"]
                                                                                            authority:nil];

    XCTestExpectation *providerExpectation = [self expectationWithDescription:@"Device info provider called"];

    [MSIDTestSwizzle instanceMethod:@selector(deviceTokenWithRequestParameters:deviceTokenParameters:completionBlock:)
                              class:[MSALDeviceInfoProvider class]
                              block:(id)^(id obj, MSIDRequestParameters *requestParams, MSALDeviceTokenParameters *deviceParams, MSIDRequestCompletionBlock callback)
    {
        [providerExpectation fulfill];
        callback([MSIDTokenResult new], nil);
    }];

    [MSIDTestSwizzle classMethod:@selector(resultForDeviceTokenResult:error:)
                           class:[MSALDeviceTokenResult class]
                           block:(id)^(id cls, MSIDTokenResult *tokenResult, NSError **error)
    {
        return mockDeviceTokenResult;
    }];

    XCTestExpectation *completionExpectation = [self expectationWithDescription:@"Get device token completion"];

    [application getDeviceTokenWithParameters:parameters
                              completionBlock:^(MSALDeviceTokenResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNotNil(result);
        XCTAssertNil(error);
        XCTAssertEqualObjects(result.accessToken, @"device_access_token");
        XCTAssertEqualObjects(result.deviceInformation, @"device_info_jwt");
        [completionExpectation fulfill];
    }];

    [self waitForExpectations:@[providerExpectation, completionExpectation] timeout:1];
}

- (void)testGetDeviceTokenForSharedDevice_whenNilResource_shouldReturnError
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];

    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    XCTAssertNotNil(application);

    XCTestExpectation *expectation = [self expectationWithDescription:@"Get device token for shared device"];
    NSString *nilResource = nil;
    [application getDeviceTokenForSharedDeviceWithResource:nilResource
                                                    scopes:nil
                                           completionBlock:^(MSALDeviceTokenResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        XCTAssertEqualObjects(error.domain, MSALErrorDomain);
        XCTAssertEqual(error.code, MSALErrorInternal);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1];
}

- (void)testGetDeviceTokenForSharedDevice_whenGetDeviceInfoFails_shouldReturnError
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];

    NSArray *querySchemes = @[@"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];

    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    XCTAssertNotNil(application);

    [MSIDTestSwizzle instanceMethod:@selector(deviceInfoWithRequestParameters:completionBlock:)
                              class:[MSALDeviceInfoProvider class]
                              block:(id)^(id obj, MSIDRequestParameters *requestParams, MSALDeviceInformationCompletionBlock callback)
    {
        NSError *internalError = MSIDCreateError(MSIDErrorDomain, MSIDErrorWorkplaceJoinRequired, @"Failed to get device info.", nil, nil, nil, nil, nil, YES);
        callback(nil, internalError);
    }];

    XCTestExpectation *expectation = [self expectationWithDescription:@"Get device token for shared device"];

    [application getDeviceTokenForSharedDeviceWithResource:@"https://resource.contoso.com"
                                                    scopes:nil
                                           completionBlock:^(MSALDeviceTokenResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1];
}

- (void)testGetDeviceTokenForSharedDevice_whenDeviceNotInSharedMode_shouldReturnError
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];

    NSArray *querySchemes = @[@"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];

    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    XCTAssertNotNil(application);

    [MSIDTestSwizzle instanceMethod:@selector(deviceInfoWithRequestParameters:completionBlock:)
                              class:[MSALDeviceInfoProvider class]
                              block:(id)^(id obj, MSIDRequestParameters *requestParams, MSALDeviceInformationCompletionBlock callback)
    {
        MSIDDeviceInfo *deviceInfo = [MSIDDeviceInfo new];
        deviceInfo.deviceMode = MSIDDeviceModePersonal;
        MSALDeviceInformation *msalDeviceInfo = [[MSALDeviceInformation alloc] initWithMSIDDeviceInfo:deviceInfo];
        callback(msalDeviceInfo, nil);
    }];

    XCTestExpectation *expectation = [self expectationWithDescription:@"Get device token for shared device"];

    [application getDeviceTokenForSharedDeviceWithResource:@"https://resource.contoso.com"
                                                    scopes:nil
                                           completionBlock:^(MSALDeviceTokenResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        XCTAssertEqualObjects(error.domain, MSALErrorDomain);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1];
}

- (void)testGetDeviceTokenForSharedDevice_whenDeviceInSharedModeButTenantIdMissing_shouldReturnError
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];

    NSArray *querySchemes = @[@"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];

    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    XCTAssertNotNil(application);

    [MSIDTestSwizzle instanceMethod:@selector(deviceInfoWithRequestParameters:completionBlock:)
                              class:[MSALDeviceInfoProvider class]
                              block:(id)^(id obj, MSIDRequestParameters *requestParams, MSALDeviceInformationCompletionBlock callback)
    {
        MSIDDeviceInfo *deviceInfo = [MSIDDeviceInfo new];
        deviceInfo.deviceMode = MSIDDeviceModeShared;
        // No tenant ID set in extraDeviceInfo
        MSALDeviceInformation *msalDeviceInfo = [[MSALDeviceInformation alloc] initWithMSIDDeviceInfo:deviceInfo];
        callback(msalDeviceInfo, nil);
    }];

    XCTestExpectation *expectation = [self expectationWithDescription:@"Get device token for shared device"];

    [application getDeviceTokenForSharedDeviceWithResource:@"https://resource.contoso.com"
                                                    scopes:nil
                                           completionBlock:^(MSALDeviceTokenResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        XCTAssertEqualObjects(error.domain, MSIDErrorDomain);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1];
}

- (void)testGetDeviceTokenForSharedDevice_whenDeviceInSharedModeAndTenantIdPresent_shouldCallGetDeviceToken
{
    NSString *scheme = [NSString stringWithFormat:@"msauth.%@", [[NSBundle mainBundle] bundleIdentifier]];
    NSArray *override = @[ @{ @"CFBundleURLSchemes" : @[scheme] } ];
    [MSIDTestBundle overrideObject:override forKey:@"CFBundleURLTypes"];

    NSArray *querySchemes = @[@"msauthv2", @"msauthv3"];
    [MSIDTestBundle overrideObject:querySchemes forKey:@"LSApplicationQueriesSchemes"];

    MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID error:nil];
    XCTAssertNotNil(application);

    [MSIDTestSwizzle instanceMethod:@selector(deviceInfoWithRequestParameters:completionBlock:)
                              class:[MSALDeviceInfoProvider class]
                              block:(id)^(id obj, MSIDRequestParameters *requestParams, MSALDeviceInformationCompletionBlock callback)
    {
        MSIDDeviceInfo *deviceInfo = [MSIDDeviceInfo new];
        deviceInfo.deviceMode = MSIDDeviceModeShared;
        NSMutableDictionary *extraDeviceInfoDict = [NSMutableDictionary new];
        extraDeviceInfoDict[MSAL_PRIMARY_REGISTRATION_TENANT_ID] = @"TestTenantID";
        deviceInfo.extraDeviceInfo = extraDeviceInfoDict;
        MSALDeviceInformation *msalDeviceInfo = [[MSALDeviceInformation alloc] initWithMSIDDeviceInfo:deviceInfo];
        callback(msalDeviceInfo, nil);
    }];

    XCTestExpectation *deviceTokenExpectation = [self expectationWithDescription:@"Device token requested"];

    MSALDeviceTokenResult *mockResult = [[MSALDeviceTokenResult alloc] initWithAccessToken:@"device_access_token"
                                                                         deviceInformation:nil
                                                                                 expiresOn:nil
                                                                                    scopes:@[]
                                                                                 authority:nil];

    [MSIDTestSwizzle instanceMethod:@selector(deviceTokenWithRequestParameters:deviceTokenParameters:completionBlock:)
                              class:[MSALDeviceInfoProvider class]
                              block:(id)^(id obj, MSIDRequestParameters *requestParams, MSALDeviceTokenParameters *deviceParams, MSIDRequestCompletionBlock callback)
    {
        XCTAssertEqualObjects(deviceParams.tenantId, @"TestTenantID");
        XCTAssertEqualObjects(deviceParams.resource, @"https://resource.contoso.com");
        [deviceTokenExpectation fulfill];
        callback([MSIDTokenResult new], nil);
    }];

    [MSIDTestSwizzle classMethod:@selector(resultForDeviceTokenResult:error:)
                           class:[MSALDeviceTokenResult class]
                           block:(id)^(id cls, MSIDTokenResult *tokenResult, NSError **error)
    {
        return mockResult;
    }];

    XCTestExpectation *completionExpectation = [self expectationWithDescription:@"Get device token for shared device"];

    [application getDeviceTokenForSharedDeviceWithResource:@"https://resource.contoso.com"
                                                    scopes:nil
                                           completionBlock:^(MSALDeviceTokenResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNotNil(result);
        XCTAssertNil(error);
        XCTAssertEqualObjects(result.accessToken, @"device_access_token");
        [completionExpectation fulfill];
    }];

    [self waitForExpectations:@[deviceTokenExpectation, completionExpectation] timeout:1];
}

#pragma mark - shouldRequestBoundAppRefreshTokens

- (void)testShouldRequestBoundAppRefreshTokens_byDefault_shouldReturnNO
{
    // The default value should be NO
    XCTAssertFalse(MSALGlobalConfig.shouldRequestBoundAppRefreshTokens);
}

- (void)testShouldRequestBoundAppRefreshTokens_whenSetToYES_shouldReturnYES
{
    MSALGlobalConfig.shouldRequestBoundAppRefreshTokens = YES;
    XCTAssertTrue(MSALGlobalConfig.shouldRequestBoundAppRefreshTokens);
}

- (void)testShouldRequestBoundAppRefreshTokens_whenSetToYESThenBackToNO_shouldReturnNO
{
    MSALGlobalConfig.shouldRequestBoundAppRefreshTokens = YES;
    XCTAssertTrue(MSALGlobalConfig.shouldRequestBoundAppRefreshTokens);
    
    MSALGlobalConfig.shouldRequestBoundAppRefreshTokens = NO;
    XCTAssertFalse(MSALGlobalConfig.shouldRequestBoundAppRefreshTokens);
}

#if TARGET_OS_IPHONE
- (void)testShouldRequestBoundAppRefreshTokens_whenSetToYESAndPCACreated_shouldEnableBartFeature
{
    // Set the global config to YES before creating the PCA
    MSALGlobalConfig.shouldRequestBoundAppRefreshTokens = YES;
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                              error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    // Verify that bart feature was enabled during PCA init
    XCTAssertTrue([[MSIDBartFeatureUtil sharedInstance] isBartFeatureEnabled]);
}

- (void)testShouldRequestBoundAppRefreshTokens_whenDefaultAndPCACreated_shouldNotEnableBartFeature
{
    // Ensure the global config is NO (default)
    MSALGlobalConfig.shouldRequestBoundAppRefreshTokens = NO;
    
    // Reset bart feature state explicitly
    [[MSIDBartFeatureUtil sharedInstance] setBartSupportInAppCache:NO];
    
    NSError *error = nil;
    __auto_type application = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                              error:&error];
    
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    
    // Verify that bart feature is not enabled
    XCTAssertFalse([[MSIDBartFeatureUtil sharedInstance] isBartFeatureEnabled]);
}

- (void)testShouldRequestBoundAppRefreshTokens_whenToggledBetweenPCACreations_shouldReflectLatestValue
{
    // First, create PCA with bound app refresh tokens enabled
    MSALGlobalConfig.shouldRequestBoundAppRefreshTokens = YES;
    
    NSError *error = nil;
    __auto_type application1 = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                               error:&error];
    
    XCTAssertNotNil(application1);
    XCTAssertNil(error);
    XCTAssertTrue([[MSIDBartFeatureUtil sharedInstance] isBartFeatureEnabled]);
    
    // Now, create PCA with bound app refresh tokens disabled
    MSALGlobalConfig.shouldRequestBoundAppRefreshTokens = NO;
    
    error = nil;
    __auto_type application2 = [[MSALPublicClientApplication alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                               error:&error];
    
    XCTAssertNotNil(application2);
    XCTAssertNil(error);
    XCTAssertFalse([[MSIDBartFeatureUtil sharedInstance] isBartFeatureEnabled]);
}
#endif

@end

#pragma mark - Request-Scoped Nested Auth Tests

@interface MSALNestedAuthTestFlightProvider : NSObject <MSIDFlightManagerInterface>

@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *flights;

@end

@implementation MSALNestedAuthTestFlightProvider

- (BOOL)boolForKey:(NSString *)flightKey
{
    return [self.flights[flightKey] boolValue];
}

- (nullable NSString *)stringForKey:(NSString *)key
{
    (void)key;
    return nil;
}

@end

@interface MSALTestRequestController : NSObject <MSIDRequestControlling>

@property (nonatomic, nullable) NSError *errorToReturn;
@property (nonatomic) NSUInteger acquireTokenCallCount;

@end

@implementation MSALTestRequestController

- (void)acquireToken:(nonnull MSIDRequestCompletionBlock)completionBlock
{
    self.acquireTokenCallCount += 1;
    NSError *error = self.errorToReturn ?: MSIDCreateError(MSIDErrorDomain,
                                                           MSIDErrorInternal,
                                                           @"Simulated terminal controller error for unit test.",
                                                           nil, nil, nil, nil, nil, YES);
    completionBlock(nil, error);
}

@end

@interface MSALTestRequestControllerFactory : NSObject <MSALRequestControllerFactoryProviding>

@property (nonatomic) MSALTestRequestController *controllerToReturn;
@property (nonatomic) NSUInteger silentControllerCallCount;
@property (nonatomic) NSUInteger interactiveControllerCallCount;
@property (nonatomic, nullable) MSIDRequestParameters *capturedSilentParameters;
@property (nonatomic, nullable) MSIDInteractiveTokenRequestParameters *capturedInteractiveParameters;
@property (nonatomic, nullable, copy) NSString *capturedPreReversalClientId;
@property (nonatomic, nullable, copy) NSString *capturedPreReversalRedirectUri;
@property (nonatomic, nullable, copy) NSString *capturedPreReversalNestedClientId;
@property (nonatomic, nullable, copy) NSString *capturedPreReversalNestedRedirectUri;

@end

@implementation MSALTestRequestControllerFactory

- (instancetype)init
{
    self = [super init];
    if (self)
    {
        _controllerToReturn = [MSALTestRequestController new];
    }
    return self;
}

- (void)captureAndReverseParametersIfNeeded:(MSIDRequestParameters *)parameters
{
    self.capturedPreReversalClientId = parameters.clientId;
    self.capturedPreReversalRedirectUri = parameters.redirectUri;
    self.capturedPreReversalNestedClientId = parameters.nestedAuthBrokerClientId;
    self.capturedPreReversalNestedRedirectUri = parameters.nestedAuthBrokerRedirectUri;

    if ([parameters isNestedAuthProtocol])
    {
        [parameters reverseNestedAuthParametersIfNeeded];
    }
}

- (nullable id<MSIDRequestControlling>)silentControllerForParameters:(nonnull MSIDRequestParameters *)parameters
                                                        forceRefresh:(BOOL)forceRefresh
                                                tokenRequestProvider:(nonnull id<MSIDTokenRequestProviding>)tokenRequestProvider
                                                               error:(NSError * _Nullable __autoreleasing * _Nullable)error
{
    (void)forceRefresh;
    (void)tokenRequestProvider;
    (void)error;
    self.silentControllerCallCount += 1;
    self.capturedSilentParameters = parameters;
    [self captureAndReverseParametersIfNeeded:parameters];
    return self.controllerToReturn;
}

- (nullable id<MSIDRequestControlling>)interactiveControllerForParameters:(nonnull MSIDInteractiveTokenRequestParameters *)parameters
                                                     tokenRequestProvider:(nonnull id<MSIDTokenRequestProviding>)tokenRequestProvider
                                                                    error:(NSError * _Nullable __autoreleasing * _Nullable)error
{
    (void)tokenRequestProvider;
    (void)error;
    self.interactiveControllerCallCount += 1;
    self.capturedInteractiveParameters = parameters;
    [self captureAndReverseParametersIfNeeded:parameters];
    return self.controllerToReturn;
}

@end

@interface MSALFailedNativeAuthenticationScheme : MSALAuthenticationSchemeBearer

@property (nonatomic) MSALAuthScheme schemeToReturn;
@property (nonatomic) NSUInteger nativeConstructionCallCount;

@end

@implementation MSALFailedNativeAuthenticationScheme

- (MSALAuthScheme)scheme
{
    return self.schemeToReturn;
}

- (NSString *)authenticationScheme
{
    switch (self.scheme)
    {
        case MSALAuthSchemeDPoP:
            return @"DPoP";
        case MSALAuthSchemePop:
            return @"Pop";
        default:
            return @"Bearer";
    }
}

- (nullable MSIDAuthenticationScheme *)createMSIDAuthenticationSchemeWithParams:(nullable NSDictionary *)params
{
    (void)params;
    self.nativeConstructionCallCount += 1;
    return nil;
}

@end

@interface MSALAuthenticationSchemeTestApplication : MSALPublicClientApplication
@end

@implementation MSALAuthenticationSchemeTestApplication

- (nullable MSIDDevicePopManager *)popManagerForAuthenticationScheme:(nullable id<MSALAuthenticationSchemeProtocol>)authenticationScheme
{
    (void)authenticationScheme;
    return nil;
}

@end

@interface MSALPublicClientApplicationAuthenticationSchemeTests : MSALTestCase

@property (nonatomic) MSALBrokeredAvailability previousBrokerAvailability;

@end

@implementation MSALPublicClientApplicationAuthenticationSchemeTests

- (void)setUp
{
    [super setUp];
    [MSIDTestBundle overrideBundleId:UNIT_TEST_DEFAULT_BUNDLE_ID];
    [MSIDTestBundle overrideObject:@[@{@"CFBundleURLSchemes" : @[UNIT_TEST_DEFAULT_REDIRECT_SCHEME]}]
                           forKey:@"CFBundleURLTypes"];
    self.previousBrokerAvailability = MSALGlobalConfig.brokerAvailability;
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;
}

- (void)tearDown
{
    MSALGlobalConfig.brokerAvailability = self.previousBrokerAvailability;
    [super tearDown];
}

- (void)assertFailedNativeScheme:(MSALAuthScheme)schemeType interactive:(BOOL)interactive
{
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                              redirectUri:UNIT_TEST_DEFAULT_REDIRECT_URI
                                                                                                authority:nil];
    NSError *error = nil;
    MSALPublicClientApplication *application = [MSALAuthenticationSchemeTestApplication applicationWithConfiguration:config
                                                                                              tokenCacheDataSource:[MSIDTestCacheDataSource new]
                                                                                                             error:&error];
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    MSALTestRequestControllerFactory *controllerFactory = [MSALTestRequestControllerFactory new];
    application.requestControllerFactory = controllerFactory;

    MSALTokenParameters *parameters = nil;
    MSALInteractiveTokenParameters *interactiveParameters = nil;
    MSALSilentTokenParameters *silentParameters = nil;
    if (interactive)
    {
        MSALWebviewParameters *webviewParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
        interactiveParameters = [[MSALInteractiveTokenParameters alloc] initWithScopes:@[@"User.Read"] webviewParameters:webviewParameters];
        parameters = interactiveParameters;
    }
    else
    {
        MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"uid.utid" objectId:@"uid" tenantId:@"utid"];
        MSALAccount *account = [[MSALAccount alloc] initWithUsername:@"user@contoso.com"
                                                    homeAccountId:accountId
                                                      environment:@"login.microsoftonline.com"
                                                   tenantProfiles:nil];
        silentParameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"] account:account];
        parameters = silentParameters;
    }

    MSALFailedNativeAuthenticationScheme *scheme = [MSALFailedNativeAuthenticationScheme new];
    scheme.schemeToReturn = schemeType;
    parameters.authenticationScheme = scheme;
    dispatch_queue_t queue = dispatch_queue_create("com.microsoft.msal.invalid-scheme-test", DISPATCH_QUEUE_SERIAL);
    static char completionQueueKey;
    dispatch_queue_set_specific(queue, &completionQueueKey, (__bridge void *)queue, NULL);
    parameters.completionBlockQueue = queue;

    XCTestExpectation *expectation = [self expectationWithDescription:@"Invalid native scheme completes once on the requested queue"];
    expectation.expectedFulfillmentCount = 1;
    expectation.assertForOverFulfill = YES;
    __block NSUInteger completionCount = 0;
    MSALCompletionBlock completion = ^(MSALResult *result, NSError *completionError)
    {
        completionCount += 1;
        XCTAssertEqual(dispatch_get_specific(&completionQueueKey), (__bridge void *)queue);
        XCTAssertNil(result);
        XCTAssertEqualObjects(completionError.domain, MSALErrorDomain);
        XCTAssertEqual(completionError.code, MSALErrorInternal);
        XCTAssertEqual([completionError.userInfo[MSALInternalErrorCodeKey] integerValue], MSALInternalErrorUnexpected);
        [expectation fulfill];
    };

    if (interactive)
    {
        [application acquireTokenWithParameters:interactiveParameters completionBlock:completion];
    }
    else
    {
        [application acquireTokenSilentWithParameters:silentParameters completionBlock:completion];
    }

    [self waitForExpectations:@[expectation] timeout:5];
    XCTAssertEqual(completionCount, 1U);
    XCTAssertEqual(scheme.nativeConstructionCallCount, 1U);
    XCTAssertEqual(controllerFactory.silentControllerCallCount, 0U);
    XCTAssertEqual(controllerFactory.interactiveControllerCallCount, 0U);
    XCTAssertEqual(controllerFactory.controllerToReturn.acquireTokenCallCount, 0U);
}

- (void)testAcquireTokenSilent_whenNativeSchemeConstructionFails_shouldRejectBeforeCreatingController
{
    for (NSNumber *scheme in @[@(MSALAuthSchemeDPoP), @(MSALAuthSchemeBearer), @(MSALAuthSchemePop)])
    {
        [self assertFailedNativeScheme:scheme.integerValue interactive:NO];
    }
}

- (void)testAcquireTokenInteractive_whenNativeSchemeConstructionFails_shouldRejectBeforeCreatingController
{
    for (NSNumber *scheme in @[@(MSALAuthSchemeDPoP), @(MSALAuthSchemeBearer), @(MSALAuthSchemePop)])
    {
        [self assertFailedNativeScheme:scheme.integerValue interactive:YES];
    }
}

@end

@interface MSALPublicClientApplicationNestedAuthTests : MSALTestCase

@property (nonatomic) MSIDTestCacheDataSource *cacheDataSource;
@property (nonatomic) MSALTestRequestControllerFactory *controllerFactory;
@property (nonatomic) MSALNestedAuthTestFlightProvider *flightProvider;
@property (nonatomic, nullable) id<MSIDFlightManagerInterface> previousFlightProvider;
@property (nonatomic) MSALBrokeredAvailability previousBrokerAvailability;

@end

@implementation MSALPublicClientApplicationNestedAuthTests

- (void)setUp
{
    [super setUp];

    [MSIDTestBundle overrideBundleId:UNIT_TEST_DEFAULT_BUNDLE_ID];
    NSArray *urlTypes = @[ @{ @"CFBundleURLSchemes" : @[UNIT_TEST_DEFAULT_REDIRECT_SCHEME] } ];
    [MSIDTestBundle overrideObject:urlTypes forKey:@"CFBundleURLTypes"];
    [MSIDTestBundle overrideObject:@[@"msauthv2", @"msauthv3"] forKey:@"LSApplicationQueriesSchemes"];

    self.cacheDataSource = [MSIDTestCacheDataSource new];
    self.controllerFactory = [MSALTestRequestControllerFactory new];
    self.flightProvider = [MSALNestedAuthTestFlightProvider new];
    self.previousFlightProvider = [MSIDFlightManager sharedInstance].flightProvider;
    [MSIDFlightManager sharedInstance].flightProvider = self.flightProvider;
    self.previousBrokerAvailability = MSALGlobalConfig.brokerAvailability;
}

- (void)tearDown
{
    MSALGlobalConfig.brokerAvailability = self.previousBrokerAvailability;
    [MSIDFlightManager sharedInstance].flightProvider = self.previousFlightProvider;
    self.previousFlightProvider = nil;
    self.flightProvider = nil;
    self.controllerFactory = nil;
    self.cacheDataSource = nil;
    [super tearDown];
}

#pragma mark - Helpers

- (MSALPublicClientApplication *)createApplicationWithConfigNestedClientId:(nullable NSString *)nestedClientId
                                                        nestedRedirectUri:(nullable NSString *)nestedRedirectUri
{
    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:UNIT_TEST_DEFAULT_REDIRECT_URI
                                                                                                  authority:nil];
    config.nestedAuthBrokerClientId = nestedClientId;
    config.nestedAuthBrokerRedirectUri = nestedRedirectUri;

    NSError *error = nil;
    MSALPublicClientApplication *application = [MSALPublicClientApplication applicationWithConfiguration:config
                                                                                    tokenCacheDataSource:self.cacheDataSource
                                                                                                   error:&error];
    XCTAssertNotNil(application);
    XCTAssertNil(error);
    application.requestControllerFactory = self.controllerFactory;
    return application;
}

- (MSALAccount *)createTestAccount
{
    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:@"uid.utid"
                                                                       objectId:@"uid"
                                                                       tenantId:@"utid"];
    return [[MSALAccount alloc] initWithUsername:@"user@contoso.com"
                                   homeAccountId:accountId
                                     environment:@"login.microsoftonline.com"
                                  tenantProfiles:nil];
}

- (MSALInteractiveTokenParameters *)createInteractiveParametersWithScopes:(NSArray<NSString *> *)scopes
{
    MSALWebviewParameters *webviewParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:[self.class sharedViewControllerStub]];
    return [[MSALInteractiveTokenParameters alloc] initWithScopes:scopes
                                                webviewParameters:webviewParameters];
}

- (void)assertInvalidNestedAuthParameterError:(nullable NSError *)error
{
    XCTAssertNotNil(error);
    XCTAssertEqualObjects(error.domain, MSALErrorDomain);
    XCTAssertEqual(error.code, MSALErrorInternal);
    XCTAssertEqual([error.userInfo[MSALInternalErrorCodeKey] integerValue], MSALInternalErrorInvalidParameter);
    XCTAssertTrue([error.userInfo[MSALErrorDescriptionKey] containsString:@"nestedAuthBrokerClientId"]);
    XCTAssertTrue([error.userInfo[MSALErrorDescriptionKey] containsString:@"nestedAuthBrokerRedirectUri"]);
}

- (void)assertCapturedNestedAuthParameters:(nullable MSIDRequestParameters *)capturedParams
                    expectedNestedClientId:(NSString *)expectedNestedClientId
                 expectedNestedRedirectUri:(NSString *)expectedNestedRedirectUri
{
    XCTAssertNotNil(capturedParams);
    XCTAssertEqualObjects(self.controllerFactory.capturedPreReversalClientId, UNIT_TEST_CLIENT_ID);
    XCTAssertEqualObjects(self.controllerFactory.capturedPreReversalRedirectUri, UNIT_TEST_DEFAULT_REDIRECT_URI);
    XCTAssertEqualObjects(self.controllerFactory.capturedPreReversalNestedClientId, expectedNestedClientId);
    XCTAssertEqualObjects(self.controllerFactory.capturedPreReversalNestedRedirectUri, expectedNestedRedirectUri);

    XCTAssertTrue([capturedParams isNestedAuthProtocol]);
    XCTAssertEqualObjects(capturedParams.clientId, expectedNestedClientId);
    XCTAssertEqualObjects(capturedParams.redirectUri, expectedNestedRedirectUri);
    XCTAssertEqualObjects(capturedParams.nestedAuthBrokerClientId, UNIT_TEST_CLIENT_ID);
    XCTAssertEqualObjects(capturedParams.nestedAuthBrokerRedirectUri, UNIT_TEST_DEFAULT_REDIRECT_URI);
}

#pragma mark - MSALTokenParameters Property Tests

- (void)testTokenParameters_nestedAuthProperties_defaultToNil_andCopyAssignedStrings
{
    MSALAccount *account = [self createTestAccount];
    MSALSilentTokenParameters *silentParams = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                        account:account];
    XCTAssertNil(silentParams.nestedAuthBrokerClientId);
    XCTAssertNil(silentParams.nestedAuthBrokerRedirectUri);

    NSMutableString *mutableClientId = [NSMutableString stringWithString:@"nested-client-id"];
    NSMutableString *mutableRedirectUri = [NSMutableString stringWithString:@"brk-host-client-id://app.contoso.com"];
    silentParams.nestedAuthBrokerClientId = mutableClientId;
    silentParams.nestedAuthBrokerRedirectUri = mutableRedirectUri;

    [mutableClientId appendString:@"-mutated"];
    [mutableRedirectUri appendString:@"/mutated"];

    XCTAssertEqualObjects(silentParams.nestedAuthBrokerClientId, @"nested-client-id");
    XCTAssertEqualObjects(silentParams.nestedAuthBrokerRedirectUri, @"brk-host-client-id://app.contoso.com");
}

#pragma mark - Silent Flow Tests

- (void)testAcquireTokenSilent_whenRequestNestedAuthParametersSet_andFeatureFlightEnabled_overridesConfig
{
    self.flightProvider.flights = @{ MSAL_FLIGHT_ENABLE_REQUEST_SCOPED_NESTED_AUTH : @YES };

    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:@"config-nested-client-id"
                                                                             nestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                      account:[self createTestAccount]];
    parameters.nestedAuthBrokerClientId = @"request-nested-client-id";
    parameters.nestedAuthBrokerRedirectUri = @"brk-host-client-id://spa.contoso.com";

    XCTestExpectation *expectation = [self expectationWithDescription:@"Silent token completion"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.silentControllerCallCount, 1U);
    XCTAssertEqual(self.controllerFactory.controllerToReturn.acquireTokenCallCount, 1U);
    [self assertCapturedNestedAuthParameters:self.controllerFactory.capturedSilentParameters
                      expectedNestedClientId:@"request-nested-client-id"
                   expectedNestedRedirectUri:@"brk-host-client-id://spa.contoso.com"];
}

- (void)testAcquireTokenSilent_whenRequestNestedAuthParametersNilOrBlank_andFeatureFlightEnabled_fallsBackToConfig
{
    self.flightProvider.flights = @{ MSAL_FLIGHT_ENABLE_REQUEST_SCOPED_NESTED_AUTH : @YES };

    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:@"config-nested-client-id"
                                                                             nestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                      account:[self createTestAccount]];
    parameters.nestedAuthBrokerClientId = @"   ";
    parameters.nestedAuthBrokerRedirectUri = nil;

    XCTestExpectation *expectation = [self expectationWithDescription:@"Silent fallback completion"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.silentControllerCallCount, 1U);
    [self assertCapturedNestedAuthParameters:self.controllerFactory.capturedSilentParameters
                      expectedNestedClientId:@"config-nested-client-id"
                   expectedNestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
}

- (void)testAcquireTokenSilent_whenOnlyNestedClientIdSet_andFeatureFlightEnabled_returnsInvalidParameterError
{
    self.flightProvider.flights = @{ MSAL_FLIGHT_ENABLE_REQUEST_SCOPED_NESTED_AUTH : @YES };

    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:nil
                                                                             nestedRedirectUri:nil];
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                      account:[self createTestAccount]];
    parameters.nestedAuthBrokerClientId = @"request-nested-client-id";

    XCTestExpectation *expectation = [self expectationWithDescription:@"Silent validation error"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        [self assertInvalidNestedAuthParameterError:error];
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.silentControllerCallCount, 0U);
    XCTAssertEqual(self.controllerFactory.controllerToReturn.acquireTokenCallCount, 0U);
}

- (void)testAcquireTokenSilent_whenOnlyNestedRedirectUriSet_andFeatureFlightEnabled_returnsInvalidParameterError
{
    self.flightProvider.flights = @{ MSAL_FLIGHT_ENABLE_REQUEST_SCOPED_NESTED_AUTH : @YES };

    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:nil
                                                                             nestedRedirectUri:nil];
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                      account:[self createTestAccount]];
    parameters.nestedAuthBrokerRedirectUri = @"brk-host-client-id://spa.contoso.com";

    XCTestExpectation *expectation = [self expectationWithDescription:@"Silent validation error"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        [self assertInvalidNestedAuthParameterError:error];
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.silentControllerCallCount, 0U);
    XCTAssertEqual(self.controllerFactory.controllerToReturn.acquireTokenCallCount, 0U);
}

- (void)testAcquireTokenSilent_whenNestedRedirectUriInvalidOrNonBrk_andFeatureFlightEnabled_returnsInvalidParameterError
{
    self.flightProvider.flights = @{ MSAL_FLIGHT_ENABLE_REQUEST_SCOPED_NESTED_AUTH : @YES };

    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:nil
                                                                             nestedRedirectUri:nil];
    NSArray<NSString *> *invalidRedirectUris = @[
        @"https://spa.contoso.com",
        @"BRK-host-client-id://spa.contoso.com",
        @"brk-://spa.contoso.com",
        @"brk-host-client-id://"
    ];

    for (NSString *invalidRedirectUri in invalidRedirectUris)
    {
        MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                          account:[self createTestAccount]];
        parameters.nestedAuthBrokerClientId = @"request-nested-client-id";
        parameters.nestedAuthBrokerRedirectUri = invalidRedirectUri;

        XCTestExpectation *expectation = [self expectationWithDescription:[NSString stringWithFormat:@"Silent invalid redirect URI: %@", invalidRedirectUri]];
        expectation.assertForOverFulfill = YES;

        [application acquireTokenSilentWithParameters:parameters
                                      completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
        {
            XCTAssertNil(result);
            [self assertInvalidNestedAuthParameterError:error];
            XCTAssertTrue([error.userInfo[MSALErrorDescriptionKey] containsString:@"brk-"]);
            [expectation fulfill];
        }];

        [self waitForExpectations:@[expectation] timeout:1.0];
    }

    XCTAssertEqual(self.controllerFactory.silentControllerCallCount, 0U);
    XCTAssertEqual(self.controllerFactory.controllerToReturn.acquireTokenCallCount, 0U);
}

- (void)testAcquireTokenSilent_whenFeatureDisabledByDefault_andRequestNestedAuthParametersSet_returnsInvalidParameterError
{
    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:@"config-nested-client-id"
                                                                             nestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                      account:[self createTestAccount]];
    parameters.nestedAuthBrokerClientId = @"request-nested-client-id";
    parameters.nestedAuthBrokerRedirectUri = @"brk-host-client-id://spa.contoso.com";

    XCTestExpectation *expectation = [self expectationWithDescription:@"Silent default-disabled error"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        [self assertInvalidNestedAuthParameterError:error];
        XCTAssertTrue([error.userInfo[MSALErrorDescriptionKey] containsString:@"not enabled"]);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.silentControllerCallCount, 0U);
    XCTAssertEqual(self.controllerFactory.controllerToReturn.acquireTokenCallCount, 0U);
}

- (void)testAcquireTokenSilent_whenFeatureDisabledByDefault_andOnlyNestedClientIdSet_returnsInvalidParameterError
{
    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:@"config-nested-client-id"
                                                                             nestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                      account:[self createTestAccount]];
    parameters.nestedAuthBrokerClientId = @"request-nested-client-id";

    XCTestExpectation *expectation = [self expectationWithDescription:@"Silent default-disabled single-param error"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        [self assertInvalidNestedAuthParameterError:error];
        XCTAssertTrue([error.userInfo[MSALErrorDescriptionKey] containsString:@"not enabled"]);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.silentControllerCallCount, 0U);
    XCTAssertEqual(self.controllerFactory.controllerToReturn.acquireTokenCallCount, 0U);
}

- (void)testAcquireTokenSilent_whenFeatureDisabledByDefault_andRequestNestedAuthParametersNilOrBlank_usesConfig
{
    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:@"config-nested-client-id"
                                                                             nestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
    MSALSilentTokenParameters *parameters = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                      account:[self createTestAccount]];
    parameters.nestedAuthBrokerClientId = @"   ";
    parameters.nestedAuthBrokerRedirectUri = nil;

    XCTestExpectation *expectation = [self expectationWithDescription:@"Silent default-disabled config fallback"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenSilentWithParameters:parameters
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.silentControllerCallCount, 1U);
    [self assertCapturedNestedAuthParameters:self.controllerFactory.capturedSilentParameters
                      expectedNestedClientId:@"config-nested-client-id"
                   expectedNestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
}

#pragma mark - Interactive Flow Tests

- (void)testAcquireTokenInteractive_whenRequestNestedAuthParametersSet_andFeatureFlightEnabled_overridesConfig
{
    self.flightProvider.flights = @{ MSAL_FLIGHT_ENABLE_REQUEST_SCOPED_NESTED_AUTH : @YES };

    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:@"config-nested-client-id"
                                                                             nestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
    MSALInteractiveTokenParameters *parameters = [self createInteractiveParametersWithScopes:@[@"User.Read"]];
    parameters.nestedAuthBrokerClientId = @"request-nested-client-id";
    parameters.nestedAuthBrokerRedirectUri = @"brk-host-client-id://spa.contoso.com";

    XCTestExpectation *expectation = [self expectationWithDescription:@"Interactive token completion"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.interactiveControllerCallCount, 1U);
    XCTAssertEqual(self.controllerFactory.controllerToReturn.acquireTokenCallCount, 1U);
    [self assertCapturedNestedAuthParameters:self.controllerFactory.capturedInteractiveParameters
                      expectedNestedClientId:@"request-nested-client-id"
                   expectedNestedRedirectUri:@"brk-host-client-id://spa.contoso.com"];
}

- (void)testAcquireTokenInteractive_whenRequestNestedAuthParametersNil_andFeatureFlightEnabled_fallsBackToConfig
{
    self.flightProvider.flights = @{ MSAL_FLIGHT_ENABLE_REQUEST_SCOPED_NESTED_AUTH : @YES };

    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:@"config-nested-client-id"
                                                                             nestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
    MSALInteractiveTokenParameters *parameters = [self createInteractiveParametersWithScopes:@[@"User.Read"]];

    XCTestExpectation *expectation = [self expectationWithDescription:@"Interactive fallback completion"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.interactiveControllerCallCount, 1U);
    [self assertCapturedNestedAuthParameters:self.controllerFactory.capturedInteractiveParameters
                      expectedNestedClientId:@"config-nested-client-id"
                   expectedNestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
}

- (void)testAcquireTokenInteractive_whenOnlyNestedClientIdSet_andFeatureFlightEnabled_returnsInvalidParameterError
{
    self.flightProvider.flights = @{ MSAL_FLIGHT_ENABLE_REQUEST_SCOPED_NESTED_AUTH : @YES };

    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:nil
                                                                             nestedRedirectUri:nil];
    MSALInteractiveTokenParameters *parameters = [self createInteractiveParametersWithScopes:@[@"User.Read"]];
    parameters.nestedAuthBrokerClientId = @"request-nested-client-id";

    XCTestExpectation *expectation = [self expectationWithDescription:@"Interactive validation error"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        [self assertInvalidNestedAuthParameterError:error];
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.interactiveControllerCallCount, 0U);
    XCTAssertEqual(self.controllerFactory.controllerToReturn.acquireTokenCallCount, 0U);
}

- (void)testAcquireTokenInteractive_whenOnlyNestedRedirectUriSet_andFeatureFlightEnabled_returnsInvalidParameterError
{
    self.flightProvider.flights = @{ MSAL_FLIGHT_ENABLE_REQUEST_SCOPED_NESTED_AUTH : @YES };

    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:nil
                                                                             nestedRedirectUri:nil];
    MSALInteractiveTokenParameters *parameters = [self createInteractiveParametersWithScopes:@[@"User.Read"]];
    parameters.nestedAuthBrokerRedirectUri = @"brk-host-client-id://spa.contoso.com";

    XCTestExpectation *expectation = [self expectationWithDescription:@"Interactive validation error"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        [self assertInvalidNestedAuthParameterError:error];
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.interactiveControllerCallCount, 0U);
    XCTAssertEqual(self.controllerFactory.controllerToReturn.acquireTokenCallCount, 0U);
}

- (void)testAcquireTokenInteractive_whenFeatureDisabledByDefault_andRequestNestedAuthParametersSet_returnsInvalidParameterError
{
    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:@"config-nested-client-id"
                                                                             nestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
    MSALInteractiveTokenParameters *parameters = [self createInteractiveParametersWithScopes:@[@"User.Read"]];
    parameters.nestedAuthBrokerClientId = @"request-nested-client-id";
    parameters.nestedAuthBrokerRedirectUri = @"brk-host-client-id://spa.contoso.com";

    XCTestExpectation *expectation = [self expectationWithDescription:@"Interactive default-disabled error"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        [self assertInvalidNestedAuthParameterError:error];
        XCTAssertTrue([error.userInfo[MSALErrorDescriptionKey] containsString:@"not enabled"]);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.interactiveControllerCallCount, 0U);
    XCTAssertEqual(self.controllerFactory.controllerToReturn.acquireTokenCallCount, 0U);
}

- (void)testAcquireTokenInteractive_whenFeatureDisabledByDefault_andOnlyNestedRedirectUriSet_returnsInvalidParameterError
{
    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:@"config-nested-client-id"
                                                                             nestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
    MSALInteractiveTokenParameters *parameters = [self createInteractiveParametersWithScopes:@[@"User.Read"]];
    parameters.nestedAuthBrokerRedirectUri = @"brk-host-client-id://spa.contoso.com";

    XCTestExpectation *expectation = [self expectationWithDescription:@"Interactive default-disabled single-param error"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        [self assertInvalidNestedAuthParameterError:error];
        XCTAssertTrue([error.userInfo[MSALErrorDescriptionKey] containsString:@"not enabled"]);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.interactiveControllerCallCount, 0U);
    XCTAssertEqual(self.controllerFactory.controllerToReturn.acquireTokenCallCount, 0U);
}

- (void)testAcquireTokenInteractive_whenFeatureDisabledByDefault_andRequestNestedAuthParametersNilOrBlank_usesConfig
{
    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:@"config-nested-client-id"
                                                                             nestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
    MSALInteractiveTokenParameters *parameters = [self createInteractiveParametersWithScopes:@[@"User.Read"]];
    parameters.nestedAuthBrokerClientId = nil;
    parameters.nestedAuthBrokerRedirectUri = @"   ";

    XCTestExpectation *expectation = [self expectationWithDescription:@"Interactive default-disabled config fallback"];
    expectation.assertForOverFulfill = YES;

    [application acquireTokenWithParameters:parameters
                            completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.interactiveControllerCallCount, 1U);
    [self assertCapturedNestedAuthParameters:self.controllerFactory.capturedInteractiveParameters
                      expectedNestedClientId:@"config-nested-client-id"
                   expectedNestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
}

- (void)testAcquireTokenInteractive_whenNestedRedirectUriInvalidOrNonBrk_andFeatureFlightEnabled_returnsInvalidParameterError
{
    self.flightProvider.flights = @{ MSAL_FLIGHT_ENABLE_REQUEST_SCOPED_NESTED_AUTH : @YES };

    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:nil
                                                                             nestedRedirectUri:nil];
    NSArray<NSString *> *invalidRedirectUris = @[
        @"https://spa.contoso.com",
        @"BRK-host-client-id://spa.contoso.com",
        @"brk-://spa.contoso.com",
        @"brk-host-client-id://"
    ];

    for (NSString *invalidRedirectUri in invalidRedirectUris)
    {
        MSALInteractiveTokenParameters *parameters = [self createInteractiveParametersWithScopes:@[@"User.Read"]];
        parameters.nestedAuthBrokerClientId = @"request-nested-client-id";
        parameters.nestedAuthBrokerRedirectUri = invalidRedirectUri;

        XCTestExpectation *expectation = [self expectationWithDescription:[NSString stringWithFormat:@"Interactive invalid redirect URI: %@", invalidRedirectUri]];
        expectation.assertForOverFulfill = YES;

        [application acquireTokenWithParameters:parameters
                                completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
        {
            XCTAssertNil(result);
            [self assertInvalidNestedAuthParameterError:error];
            XCTAssertTrue([error.userInfo[MSALErrorDescriptionKey] containsString:@"brk-"]);
            [expectation fulfill];
        }];

        [self waitForExpectations:@[expectation] timeout:1.0];
    }

    XCTAssertEqual(self.controllerFactory.interactiveControllerCallCount, 0U);
    XCTAssertEqual(self.controllerFactory.controllerToReturn.acquireTokenCallCount, 0U);
}

- (void)testAcquireToken_whenReusingApplicationAcrossMultipleRequests_isolatesPerRequestNestedAuthParameters
{
    self.flightProvider.flights = @{ MSAL_FLIGHT_ENABLE_REQUEST_SCOPED_NESTED_AUTH : @YES };

    MSALPublicClientApplication *application = [self createApplicationWithConfigNestedClientId:@"config-nested-client-id"
                                                                             nestedRedirectUri:@"brk-host-client-id://config.contoso.com"];
    MSALAccount *account = [self createTestAccount];

    MSALSilentTokenParameters *parametersAppA = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                          account:account];
    parametersAppA.nestedAuthBrokerClientId = @"app-a-client-id";
    parametersAppA.nestedAuthBrokerRedirectUri = @"brk-host-client-id://appa.contoso.com";

    XCTestExpectation *expectationAppA = [self expectationWithDescription:@"App A silent completion"];
    expectationAppA.assertForOverFulfill = YES;
    [application acquireTokenSilentWithParameters:parametersAppA
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        [expectationAppA fulfill];
    }];
    [self waitForExpectations:@[expectationAppA] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.silentControllerCallCount, 1U);
    [self assertCapturedNestedAuthParameters:self.controllerFactory.capturedSilentParameters
                      expectedNestedClientId:@"app-a-client-id"
                   expectedNestedRedirectUri:@"brk-host-client-id://appa.contoso.com"];

    MSALInteractiveTokenParameters *parametersAppB = [self createInteractiveParametersWithScopes:@[@"User.Read"]];
    parametersAppB.nestedAuthBrokerClientId = @"app-b-client-id";
    parametersAppB.nestedAuthBrokerRedirectUri = @"brk-host-client-id://appb.contoso.com";

    XCTestExpectation *expectationAppB = [self expectationWithDescription:@"App B interactive completion"];
    expectationAppB.assertForOverFulfill = YES;
    [application acquireTokenWithParameters:parametersAppB
                            completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        [expectationAppB fulfill];
    }];
    [self waitForExpectations:@[expectationAppB] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.interactiveControllerCallCount, 1U);
    [self assertCapturedNestedAuthParameters:self.controllerFactory.capturedInteractiveParameters
                      expectedNestedClientId:@"app-b-client-id"
                   expectedNestedRedirectUri:@"brk-host-client-id://appb.contoso.com"];

    MSALSilentTokenParameters *parametersFallback = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                              account:account];

    XCTestExpectation *expectationFallback = [self expectationWithDescription:@"Config fallback silent completion"];
    expectationFallback.assertForOverFulfill = YES;
    [application acquireTokenSilentWithParameters:parametersFallback
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(result);
        XCTAssertNotNil(error);
        [expectationFallback fulfill];
    }];
    [self waitForExpectations:@[expectationFallback] timeout:1.0];

    XCTAssertEqual(self.controllerFactory.silentControllerCallCount, 2U);
    XCTAssertEqual(self.controllerFactory.controllerToReturn.acquireTokenCallCount, 3U);
    [self assertCapturedNestedAuthParameters:self.controllerFactory.capturedSilentParameters
                      expectedNestedClientId:@"config-nested-client-id"
                   expectedNestedRedirectUri:@"brk-host-client-id://config.contoso.com"];

    XCTAssertEqualObjects(application.configuration.clientId, UNIT_TEST_CLIENT_ID);
    XCTAssertEqualObjects(application.configuration.redirectUri, UNIT_TEST_DEFAULT_REDIRECT_URI);
    XCTAssertEqualObjects(application.configuration.nestedAuthBrokerClientId, @"config-nested-client-id");
    XCTAssertEqualObjects(application.configuration.nestedAuthBrokerRedirectUri, @"brk-host-client-id://config.contoso.com");
}

- (void)seedCachedAccessToken:(NSString *)accessToken
                  forClientId:(NSString *)clientId
                  redirectUri:(NSString *)redirectUri
                    authority:(NSString *)authority
                inApplication:(MSALPublicClientApplication *)application
{
    MSIDAADV2TokenResponse *response = [MSIDTestTokenResponse v2TokenResponseWithAT:accessToken
                                                                                 RT:[NSString stringWithFormat:@"rt-%@", clientId]
                                                                             scopes:[[NSOrderedSet alloc] initWithArray:@[@"user.read"]]
                                                                            idToken:[MSIDTestIdTokenUtil defaultV2IdToken]
                                                                                uid:DEFAULT_TEST_UID
                                                                               utid:DEFAULT_TEST_UTID
                                                                           familyId:nil];

    MSIDConfiguration *configuration = [[MSIDConfiguration alloc] initWithAuthority:[authority aadAuthority]
                                                                        redirectUri:redirectUri
                                                                           clientId:clientId
                                                                             target:@"user.read"];

    NSError *saveError = nil;
    BOOL saved = [application.tokenCache saveTokensWithConfiguration:configuration
                                                            response:response
                                                             factory:[MSIDAADV2Oauth2Factory new]
                                                             context:nil
                                                               error:&saveError];
    XCTAssertTrue(saved);
    XCTAssertNil(saveError);
}

- (void)testAcquireTokenSilent_whenRealControllerFactoryAndDistinctCachedTokens_returnsMatchingNestedAppToken
{
    self.flightProvider.flights = @{ MSAL_FLIGHT_ENABLE_REQUEST_SCOPED_NESTED_AUTH : @YES };
    MSALGlobalConfig.brokerAvailability = MSALBrokeredAvailabilityNone;

    MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:UNIT_TEST_CLIENT_ID
                                                                                                redirectUri:UNIT_TEST_DEFAULT_REDIRECT_URI
                                                                                                  authority:nil];
    config.nestedAuthBrokerClientId = @"config-nested-client-id";
    config.nestedAuthBrokerRedirectUri = @"brk-host-client-id://config.contoso.com";

    NSError *initError = nil;
    MSALPublicClientApplication *application = [MSALPublicClientApplication applicationWithConfiguration:config
                                                                                    tokenCacheDataSource:self.cacheDataSource
                                                                                                   error:&initError];
    XCTAssertNotNil(application);
    XCTAssertNil(initError);

    MSALAccountId *accountId = [[MSALAccountId alloc] initWithAccountIdentifier:DEFAULT_TEST_HOME_ACCOUNT_ID
                                                                       objectId:DEFAULT_TEST_UID
                                                                       tenantId:DEFAULT_TEST_UTID];
    MSALAccount *account = [[MSALAccount alloc] initWithUsername:DEFAULT_TEST_ID_TOKEN_USERNAME
                                                   homeAccountId:accountId
                                                     environment:DEFAULT_TEST_ENVIRONMENT
                                                  tenantProfiles:nil];

    [application.accountMetadataCache updateAuthorityURL:[NSURL URLWithString:DEFAULT_TEST_AUTHORITY_GUID]
                                           forRequestURL:[NSURL URLWithString:DEFAULT_TEST_AUTHORITY]
                                           homeAccountId:accountId.identifier
                                                clientId:UNIT_TEST_CLIENT_ID
                                           instanceAware:NO
                                                 context:nil
                                                   error:nil];

    [MSIDTestURLSession addResponse:[MSIDTestURLResponse discoveryResponseForAuthority:DEFAULT_TEST_AUTHORITY_GUID]];

    [self seedCachedAccessToken:@"host-access-token"
                    forClientId:UNIT_TEST_CLIENT_ID
                    redirectUri:UNIT_TEST_DEFAULT_REDIRECT_URI
                      authority:DEFAULT_TEST_AUTHORITY_GUID
                  inApplication:application];
    [self seedCachedAccessToken:@"config-nested-access-token"
                    forClientId:@"config-nested-client-id"
                    redirectUri:@"brk-host-client-id://config.contoso.com"
                      authority:DEFAULT_TEST_AUTHORITY_GUID
                  inApplication:application];
    [self seedCachedAccessToken:@"app-a-access-token"
                    forClientId:@"app-a-client-id"
                    redirectUri:@"brk-host-client-id://appa.contoso.com"
                      authority:DEFAULT_TEST_AUTHORITY_GUID
                  inApplication:application];
    [self seedCachedAccessToken:@"app-b-access-token"
                    forClientId:@"app-b-client-id"
                    redirectUri:@"brk-host-client-id://appb.contoso.com"
                      authority:DEFAULT_TEST_AUTHORITY_GUID
                  inApplication:application];

    MSALSilentTokenParameters *parametersAppA = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                          account:account];
    parametersAppA.nestedAuthBrokerClientId = @"app-a-client-id";
    parametersAppA.nestedAuthBrokerRedirectUri = @"brk-host-client-id://appa.contoso.com";

    XCTestExpectation *expectationAppA = [self expectationWithDescription:@"App A silent cache hit"];
    expectationAppA.assertForOverFulfill = YES;
    [application acquireTokenSilentWithParameters:parametersAppA
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(error);
        XCTAssertNotNil(result);
        XCTAssertEqualObjects(result.accessToken, @"app-a-access-token");
        [expectationAppA fulfill];
    }];
    [self waitForExpectations:@[expectationAppA] timeout:1.0];

    MSALSilentTokenParameters *parametersAppB = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                          account:account];
    parametersAppB.nestedAuthBrokerClientId = @"app-b-client-id";
    parametersAppB.nestedAuthBrokerRedirectUri = @"brk-host-client-id://appb.contoso.com";

    XCTestExpectation *expectationAppB = [self expectationWithDescription:@"App B silent cache hit"];
    expectationAppB.assertForOverFulfill = YES;
    [application acquireTokenSilentWithParameters:parametersAppB
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(error);
        XCTAssertNotNil(result);
        XCTAssertEqualObjects(result.accessToken, @"app-b-access-token");
        [expectationAppB fulfill];
    }];
    [self waitForExpectations:@[expectationAppB] timeout:1.0];

    MSALSilentTokenParameters *parametersFallback = [[MSALSilentTokenParameters alloc] initWithScopes:@[@"User.Read"]
                                                                                              account:account];

    XCTestExpectation *expectationFallback = [self expectationWithDescription:@"Config fallback silent cache hit"];
    expectationFallback.assertForOverFulfill = YES;
    [application acquireTokenSilentWithParameters:parametersFallback
                                  completionBlock:^(MSALResult * _Nullable result, NSError * _Nullable error)
    {
        XCTAssertNil(error);
        XCTAssertNotNil(result);
        XCTAssertEqualObjects(result.accessToken, @"config-nested-access-token");
        [expectationFallback fulfill];
    }];
    [self waitForExpectations:@[expectationFallback] timeout:1.0];
}

@end
