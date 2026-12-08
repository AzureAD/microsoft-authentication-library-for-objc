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

#import "MSALTestAppDPoPScheme.h"
#import "MSIDAuthenticationSchemeDPoP.h"
#import "MSIDAccessToken.h"
#import "MSIDAssymetricKeyPair.h"
#import "MSIDDevicePopManager.h"
#import "MSIDJWTHelper.h"
#import "MSALPublicClientApplication.h"
#import "MSALDeviceInformation.h"
#import "MSIDBrokerConstants.h"
#import "MSIDError.h"
#import "MSIDLogger+Internal.h"
#import "MSIDOAuth2Constants.h"
#import "NSData+MSIDExtensions.h"
#import "NSDictionary+MSIDExtensions.h"
#import "NSString+MSIDExtensions.h"

@interface MSALTestAppDPoPScheme ()
@property (nonatomic, copy) NSURL *requestURL;
@property (nonatomic, copy) NSString *httpMethod;
@property (nonatomic) MSIDAssymetricKeyPair *keyPair;
@property (nonatomic, readwrite, copy) NSDictionary<NSString *, NSString *> *authorizationHeaders;
@property (nonatomic) BOOL proofUsed;
@property (nonatomic, readwrite) BOOL resourceValidationEnabled;
@end

@implementation MSALTestAppDPoPScheme

+ (instancetype)schemeWithProfile:(NSDictionary *)profile error:(NSError **)error
{
    NSString *url = [profile msidStringObjectForKey:@"dpopRequestUrl"];
    NSString *method = profile[@"dpopHttpMethod"] ?: @"GET";
    NSNumber *validateResource = profile[@"dpopValidateResource"];
    if (validateResource && ![validateResource isKindOfClass:NSNumber.class])
    {
        MSIDFillAndLogError(error, MSIDErrorInvalidInternalParameter, @"dpopValidateResource must be a boolean.", nil);
        return nil;
    }
    return [[self alloc] initWithRequestURL:url ? [NSURL URLWithString:url] : nil
                                httpMethod:method
                                   keyPair:nil
                 resourceValidationEnabled:validateResource ? validateResource.boolValue : YES
                                     error:error];
}

- (instancetype)initWithRequestURL:(NSURL *)url
                        httpMethod:(NSString *)method
                           keyPair:(MSIDAssymetricKeyPair *)keyPair
                             error:(NSError **)error
{
    return [self initWithRequestURL:url httpMethod:method keyPair:keyPair resourceValidationEnabled:YES error:error];
}

- (instancetype)initWithRequestURL:(NSURL *)url
                        httpMethod:(NSString *)method
                           keyPair:(MSIDAssymetricKeyPair *)keyPair
         resourceValidationEnabled:(BOOL)resourceValidationEnabled
                             error:(NSError **)error
{
    NSURLComponents *components = url ? [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO] : nil;
    NSArray *methods = @[@"GET", @"HEAD", @"POST", @"PUT", @"PATCH", @"DELETE", @"OPTIONS"];
    NSString *normalizedMethod = [method isKindOfClass:NSString.class] ? method.uppercaseString : nil;
    BOOL validTarget = [components.scheme.lowercaseString isEqualToString:@"https"] && components.host.length &&
        !components.user && !components.password;
    if ((resourceValidationEnabled && !validTarget) || ![methods containsObject:normalizedMethod ?: @""])
    {
        MSIDFillAndLogError(error, MSIDErrorInvalidInternalParameter,
                           @"DPoP test profiles require a valid HTTP method and an HTTPS URL when resource validation is enabled.", nil);
        return nil;
    }
    self = [super init];
    if (self)
    {
        _requestURL = [url copy];
        _httpMethod = [normalizedMethod copy];
        _keyPair = keyPair;
        _resourceValidationEnabled = resourceValidationEnabled;
    }
    return self;
}

- (MSALAuthScheme)scheme
{
    return MSALAuthSchemeDPoP;
}

- (NSString *)authenticationScheme
{
    return MSID_OAUTH2_DPOP;
}

- (NSDictionary *)getSchemeParameters:(MSIDDevicePopManager *)popManager
{
    @synchronized(self)
    {
        self.keyPair = self.keyPair ?: popManager.keyPair;
    }
    NSData *publicData = [self.keyPair.stkJwk dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *jwk = publicData ? [NSJSONSerialization JSONObjectWithData:publicData options:0 error:nil] : nil;
    if (![jwk[@"kty"] isEqualToString:@"RSA"] || !self.keyPair.kid.length ||
        !self.keyPair.publicKeyRef || SecKeyGetBlockSize(self.keyPair.publicKeyRef) < 256)
    {
        MSID_LOG_WITH_CTX(MSIDLogLevelError, nil, @"The DPoP validation client requires an available caller-owned RSA key.");
        return nil;
    }
    NSData *confirmation = [NSJSONSerialization dataWithJSONObject:@{@"kid": self.keyPair.kid, @"xms_ksl": @"sw"}
                                                          options:0 error:nil];
    return @{MSID_OAUTH2_TOKEN_TYPE: MSID_OAUTH2_DPOP,
             MSID_OAUTH2_REQUEST_CONFIRMATION: [confirmation msidBase64UrlEncodedString]};
}

- (id)copyWithZone:(NSZone *)zone
{
    MSALTestAppDPoPScheme *copy = [[self.class allocWithZone:zone] initWithRequestURL:self.requestURL
                                                                       httpMethod:self.httpMethod
                                                                          keyPair:self.keyPair
                                                        resourceValidationEnabled:self.resourceValidationEnabled
                                                                            error:nil];
    copy.proofSigningKeyPair = self.proofSigningKeyPair;
    copy.authorizationHeaders = self.authorizationHeaders;
    copy.proofUsed = self.proofUsed;
    return copy;
}

- (MSIDAuthenticationScheme *)createMSIDAuthenticationSchemeWithParams:(NSDictionary *)parameters
{
    return [[MSIDAuthenticationSchemeDPoP alloc] initWithSchemeParameters:parameters];
}

- (NSString *)getClientAccessToken:(MSIDAccessToken *)accessToken
                        popManager:(MSIDDevicePopManager *)popManager
                             error:(NSError **)error
{
    self.authorizationHeaders = nil;
    NSDictionary *parameters = [self getSchemeParameters:popManager];
    MSIDAuthenticationScheme *scheme = parameters ? [self createMSIDAuthenticationSchemeWithParams:parameters] : nil;
    if (!scheme || ![scheme matchAccessTokenKeyThumbprint:accessToken] || !accessToken.accessToken.length)
    {
        MSIDFillAndLogError(error, MSIDErrorServerInvalidResponse, @"Invalid DPoP token or caller-key association.", nil);
        return nil;
    }
    if (!self.resourceValidationEnabled)
    {
        return accessToken.accessToken;
    }
    MSIDAssymetricKeyPair *signer = self.proofSigningKeyPair ?: self.keyPair;
    NSData *publicData = [signer.stkJwk dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *jwk = publicData ? [NSJSONSerialization JSONObjectWithData:publicData options:0 error:nil] : nil;
    if (![jwk[@"kty"] isEqualToString:@"RSA"] || !signer.privateKeyRef || !signer.publicKeyRef)
    {
        MSIDFillAndLogError(error, MSIDErrorInvalidInternalParameter, @"An RSA proof signing key is required.", nil);
        return nil;
    }
    NSURLComponents *target = [NSURLComponents componentsWithURL:self.requestURL resolvingAgainstBaseURL:NO];
    target.query = nil;
    target.fragment = nil;
    target.scheme = target.scheme.lowercaseString;
    target.host = target.host.lowercaseString;
    if (target.port.integerValue == 443)
    {
        target.port = nil;
    }
    if (!target.percentEncodedPath.length)
    {
        target.percentEncodedPath = @"/";
    }
    NSData *tokenData = [accessToken.accessToken dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *header = @{@"typ": @"dpop+jwt", @"alg": @"RS256", @"jwk": jwk};
    NSDictionary *payload = @{@"htm": self.httpMethod, @"htu": target.URL.absoluteString,
                               @"iat": @((NSInteger)[NSDate date].timeIntervalSince1970),
                               @"jti": [NSUUID UUID].UUIDString,
                               @"ath": [[tokenData msidSHA256] msidBase64UrlEncodedString]};
    NSString *proof = [MSIDJWTHelper createSignedJWTforHeader:header payload:payload signingKey:signer.privateKeyRef];
    NSArray<NSString *> *parts = [proof componentsSeparatedByString:@"."];
    if (parts.count != 3 ||
        [NSData msidDataFromBase64UrlEncodedString:parts.lastObject].length != SecKeyGetBlockSize(signer.publicKeyRef))
    {
        MSIDFillAndLogError(error, MSIDErrorInternal, @"Failed to create a DPoP resource proof.", nil);
        return nil;
    }
    self.authorizationHeaders = @{@"Authorization": [self getAuthorizationHeader:accessToken.accessToken], @"DPoP": proof};
    self.proofUsed = NO;
    return accessToken.accessToken;
}

- (NSString *)getAuthorizationHeader:(NSString *)accessToken
{
    return [@"DPoP " stringByAppendingString:accessToken];
}

- (NSURLRequest *)resourceRequestWithError:(NSError **)error
{
    if (!self.resourceValidationEnabled)
    {
        MSIDFillAndLogError(error, MSIDErrorUnsupportedFunctionality, @"Resource validation is disabled for this Broker-only profile.", nil);
        return nil;
    }
    if (self.authorizationHeaders.count != 2 || self.proofUsed)
    {
        MSIDFillAndLogError(error, MSIDErrorInvalidInternalParameter, @"Acquire a fresh DPoP result before another resource attempt.", nil);
        return nil;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:self.requestURL];
    request.HTTPMethod = self.httpMethod;
    request.allHTTPHeaderFields = self.authorizationHeaders;
    return request;
}

- (void)validateResourceWithCompletion:(void (^)(NSInteger, NSError *))completion
{
    NSError *error = nil;
    NSURLRequest *request = [self resourceRequestWithError:&error];
    if (!request)
    {
        completion(0, error);
        return;
    }
    self.proofUsed = YES;
    NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.URLCache = nil;
    configuration.URLCredentialStorage = nil;
    configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration
                                                         delegate:self
                                                    delegateQueue:nil];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request
                                                             completionHandler:^(__unused NSData *data, NSURLResponse *response, NSError *requestError)
    {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        [session finishTasksAndInvalidate];
        completion(status, requestError);
    }];
    [task resume];
}

- (void)URLSession:(__unused NSURLSession *)session
              task:(__unused NSURLSessionTask *)task
 willPerformHTTPRedirection:(__unused NSHTTPURLResponse *)response
        newRequest:(__unused NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler
{
    // A redirect is a different target and requires a newly acquired proof.
    completionHandler(nil);
}

+ (void)performWithApplication:(MSALPublicClientApplication *)application
                        scheme:(id<MSALAuthenticationSchemeProtocol>)scheme
                     operation:(void (^)(void))operation
                       failure:(void (^)(NSError *))failure
{
    if (scheme.scheme != MSALAuthSchemeDPoP)
    {
        operation();
        return;
    }
    [application getDeviceInformationWithParameters:nil completionBlock:^(MSALDeviceInformation *information, NSError *error)
    {
        id value = information.extraDeviceInformation[MSID_BROKER_CALLER_KEY_DPOP_CAPABILITY];
        BOOL supportsSSO = [value isKindOfClass:NSString.class] &&
            [[value componentsSeparatedByString:@","] containsObject:@"sso_extension"];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!supportsSSO)
            {
                NSError *supportError = error ?: MSIDCreateError(MSIDErrorDomain, MSIDErrorUnsupportedFunctionality,
                                                                 @"The receiver did not advertise caller-key DPoP support.",
                                                                 nil, nil, nil, nil, nil, YES);
                failure(supportError);
                return;
            }
            operation();
        });
    }];
}

@end
