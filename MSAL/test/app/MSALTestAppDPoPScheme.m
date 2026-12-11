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
#import "MSIDError.h"
#import "MSIDLogger+Internal.h"
#import "MSIDOAuth2Constants.h"
#import "NSData+MSIDExtensions.h"
#import "NSDictionary+MSIDExtensions.h"
#import "NSString+MSIDExtensions.h"

@interface MSALTestAppDPoPResponseDelegate : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, copy) void (^completion)(NSURLResponse *, NSError *);
- (instancetype)initWithCompletion:(void (^)(NSURLResponse *, NSError *))completion;
- (void)completeWithResponse:(NSURLResponse *)response error:(NSError *)error;
@end

@implementation MSALTestAppDPoPResponseDelegate

- (instancetype)initWithCompletion:(void (^)(NSURLResponse *, NSError *))completion
{
    self = [super init];
    if (self)
    {
        _completion = [completion copy];
    }
    return self;
}

- (void)completeWithResponse:(NSURLResponse *)response error:(NSError *)error
{
    void (^completion)(NSURLResponse *, NSError *) = nil;
    @synchronized(self)
    {
        completion = self.completion;
        self.completion = nil;
    }
    if (completion)
    {
        completion(response, error);
    }
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(__unused NSURLSessionDataTask *)dataTask
 didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler
{
    // Validation observes headers only; cancel before downloading a resource body.
    completionHandler(NSURLSessionResponseCancel);
    [self completeWithResponse:response error:nil];
    [session finishTasksAndInvalidate];
}

- (void)URLSession:(NSURLSession *)session
              task:(__unused NSURLSessionTask *)task
 didCompleteWithError:(NSError *)error
{
    [self completeWithResponse:nil error:error];
    [session finishTasksAndInvalidate];
}

- (void)URLSession:(__unused NSURLSession *)session
              task:(__unused NSURLSessionTask *)task
 willPerformHTTPRedirection:(__unused NSHTTPURLResponse *)response
        newRequest:(__unused NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler
{
    completionHandler(nil);
}

@end

@interface MSALTestAppDPoPResourceResult ()
@property (nonatomic, readwrite, copy) NSString *caseName;
@property (nonatomic, readwrite) MSALTestAppDPoPResourceVerdict verdict;
@property (nonatomic, readwrite) NSInteger statusCode;
@property (nonatomic, readwrite) NSUInteger attempts;
@property (nonatomic, readwrite, copy) NSString *detail;
@end

@implementation MSALTestAppDPoPResourceResult
@end

@interface MSALTestAppDPoPScheme ()
@property (nonatomic, copy) NSURL *requestURL;
@property (nonatomic, copy) NSString *httpMethod;
@property (nonatomic) MSIDAssymetricKeyPair *keyPair;
@property (nonatomic, readwrite, copy) NSDictionary<NSString *, NSString *> *authorizationHeaders;
@property (nonatomic) BOOL proofUsed;
@property (nonatomic, readwrite) BOOL resourceValidationEnabled;
@property (nonatomic, readwrite) BOOL bindingValidationEnabled;
@property (nonatomic, copy) NSString *resourceAccessToken;
@property (nonatomic) MSIDAssymetricKeyPair *resourceProofSigningKeyPair;
@end

@implementation MSALTestAppDPoPScheme

+ (instancetype)schemeWithProfile:(NSDictionary *)profile error:(NSError **)error
{
    NSString *url = [profile msidStringObjectForKey:@"dpopRequestUrl"];
    NSString *method = profile[@"dpopHttpMethod"] ?: @"GET";
    NSNumber *validateResource = profile[@"dpopValidateResource"];
    NSNumber *validateBinding = profile[@"dpopValidateBinding"];
    if ((validateResource && ![validateResource isKindOfClass:NSNumber.class]) ||
        (validateBinding && ![validateBinding isKindOfClass:NSNumber.class]))
    {
        MSIDFillAndLogError(error, MSIDErrorInvalidInternalParameter, @"DPoP validation mode settings must be booleans.", nil);
        return nil;
    }
    BOOL resourceEnabled = validateResource ? validateResource.boolValue : YES;
    if (validateBinding.boolValue && !resourceEnabled)
    {
        MSIDFillAndLogError(error, MSIDErrorInvalidInternalParameter, @"Binding acceptance requires resource validation.", nil);
        return nil;
    }
    MSALTestAppDPoPScheme *scheme = [[self alloc] initWithRequestURL:url ? [NSURL URLWithString:url] : nil
                                                       httpMethod:method
                                                          keyPair:nil
                                        resourceValidationEnabled:resourceEnabled
                                                            error:error];
    scheme.bindingValidationEnabled = validateBinding.boolValue;
    return scheme;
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

- (nullable MSIDAssymetricKeyPair *)resolvedCallerKeyPairWithPopManager:(nullable MSIDDevicePopManager *)popManager
{
    @synchronized(self)
    {
        self.keyPair = self.keyPair ?: popManager.keyPair;
        return self.keyPair;
    }
}

- (NSDictionary *)getSchemeParameters:(MSIDDevicePopManager *)popManager
{
    MSIDAssymetricKeyPair *keyPair = [self resolvedCallerKeyPairWithPopManager:popManager];
    NSData *publicData = [keyPair.stkJwk dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *jwk = publicData ? [NSJSONSerialization JSONObjectWithData:publicData options:0 error:nil] : nil;
    if (![jwk[@"kty"] isEqualToString:@"RSA"] || !keyPair.kid.length ||
        !keyPair.publicKeyRef || SecKeyGetBlockSize(keyPair.publicKeyRef) < 256)
    {
        MSID_LOG_WITH_CTX(MSIDLogLevelError, nil, @"The DPoP validation client requires an available caller-owned RSA key.");
        return nil;
    }
    NSData *confirmation = [NSJSONSerialization dataWithJSONObject:@{@"kid": keyPair.kid, @"xms_ksl": @"sw"}
                                                          options:0 error:nil];
    return @{MSID_OAUTH2_TOKEN_TYPE: MSID_OAUTH2_DPOP,
             MSID_OAUTH2_REQUEST_CONFIRMATION: [confirmation msidBase64UrlEncodedString]};
}

- (MSIDAuthenticationScheme *)createMSIDAuthenticationSchemeWithParams:(NSDictionary *)parameters
{
    return [[MSIDAuthenticationSchemeDPoP alloc] initWithSchemeParameters:parameters];
}

- (nullable instancetype)prepareForResultWithAccessToken:(nullable MSIDAccessToken *)accessToken
                                              popManager:(nullable MSIDDevicePopManager *)popManager
                                           correlationId:(nullable NSUUID *)correlationId
                                       clientAccessToken:(NSString * _Nullable * _Nonnull)clientAccessToken
                                                   error:(NSError * _Nullable * _Nullable)error
{
    if (!accessToken)
    {
        MSIDFillAndLogError(error, MSIDErrorServerInvalidResponse, @"Caller-key DPoP result has no valid access token.", correlationId);
        return nil;
    }

    MSALTestAppDPoPScheme *resultScheme = [[self.class alloc] initWithRequestURL:self.requestURL
                                                                  httpMethod:self.httpMethod
                                                                     keyPair:[self resolvedCallerKeyPairWithPopManager:popManager]
                                                   resourceValidationEnabled:self.resourceValidationEnabled
                                                                       error:error];
    if (!resultScheme)
    {
        return nil;
    }
    resultScheme.proofSigningKeyPair = self.proofSigningKeyPair;
    resultScheme.bindingValidationEnabled = self.bindingValidationEnabled;

    NSError *projectionError = nil;
    NSString *projectedAccessToken = [resultScheme getClientAccessToken:accessToken popManager:nil error:&projectionError];
    if ([NSString msidIsStringNilOrBlank:projectedAccessToken])
    {
        if (projectionError)
        {
            if (error)
            {
                *error = projectionError;
            }
        }
        else
        {
            MSIDFillAndLogError(error, MSIDErrorServerInvalidResponse, @"Caller-key DPoP result has no valid access token.", correlationId);
        }
        return nil;
    }
    *clientAccessToken = projectedAccessToken;
    return resultScheme;
}

- (NSString *)getClientAccessToken:(MSIDAccessToken *)accessToken
                        popManager:(MSIDDevicePopManager *)popManager
                             error:(NSError **)error
{
    self.authorizationHeaders = nil;
    self.resourceAccessToken = nil;
    self.resourceProofSigningKeyPair = nil;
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
    NSDictionary *headers = [self authorizationHeadersForToken:accessToken.accessToken signer:signer nonce:nil error:error];
    if (!headers)
    {
        return nil;
    }
    self.resourceAccessToken = accessToken.accessToken;
    self.resourceProofSigningKeyPair = signer;
    self.authorizationHeaders = headers;
    self.proofUsed = NO;
    return accessToken.accessToken;
}

- (NSURL *)normalizedResourceURL:(NSURL *)url includeQuery:(BOOL)includeQuery
{
    if (!url)
    {
        return nil;
    }
    NSURLComponents *target = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!includeQuery)
    {
        target.query = nil;
    }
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
    return target.URL;
}

- (NSNumber *)proofIssuedAt
{
    return @((NSInteger)[NSDate date].timeIntervalSince1970);
}

- (NSDictionary *)authorizationHeadersForToken:(NSString *)accessToken
                                        signer:(MSIDAssymetricKeyPair *)signer
                                         nonce:(NSString *)nonce
                                         error:(NSError **)error
{
    NSData *publicData = [signer.stkJwk dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *jwk = publicData ? [NSJSONSerialization JSONObjectWithData:publicData options:0 error:nil] : nil;
    if (![jwk[@"kty"] isEqualToString:@"RSA"] || !signer.privateKeyRef || !signer.publicKeyRef ||
        SecKeyGetBlockSize(signer.publicKeyRef) < 256)
    {
        MSIDFillAndLogError(error, MSIDErrorInvalidInternalParameter, @"An RSA proof signing key is required.", nil);
        return nil;
    }
    NSData *tokenData = [accessToken dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *header = @{@"typ": @"dpop+jwt", @"alg": @"RS256", @"jwk": jwk};
    NSMutableDictionary *payload = [@{@"htm": self.httpMethod,
                                      @"htu": [self normalizedResourceURL:self.requestURL includeQuery:NO].absoluteString,
                                      @"iat": [self proofIssuedAt], @"jti": [NSUUID UUID].UUIDString,
                                      @"ath": [[tokenData msidSHA256] msidBase64UrlEncodedString]} mutableCopy];
    if (nonce)
    {
        payload[@"nonce"] = nonce;
    }
    NSString *proof = [MSIDJWTHelper createSignedJWTforHeader:header payload:payload signingKey:signer.privateKeyRef];
    NSArray<NSString *> *parts = [proof componentsSeparatedByString:@"."];
    if (parts.count != 3 ||
        [NSData msidDataFromBase64UrlEncodedString:parts.lastObject].length != SecKeyGetBlockSize(signer.publicKeyRef))
    {
        MSIDFillAndLogError(error, MSIDErrorInternal, @"Failed to create a DPoP resource proof.", nil);
        return nil;
    }
    return @{@"Authorization": [self getAuthorizationHeader:accessToken], @"DPoP": proof};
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
    if (self.authorizationHeaders.count != 2 || !self.resourceAccessToken.length || self.proofUsed)
    {
        MSIDFillAndLogError(error, MSIDErrorInvalidInternalParameter, @"Acquire a fresh DPoP result before another resource attempt.", nil);
        return nil;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:self.requestURL];
    request.HTTPMethod = self.httpMethod;
    request.allHTTPHeaderFields = self.authorizationHeaders;
    request.HTTPShouldHandleCookies = NO;
    request.timeoutInterval = 30;
    return request;
}

- (NSURLRequest *)claimResourceRequestWithError:(NSError **)error
{
    @synchronized(self)
    {
        NSURLRequest *request = [self resourceRequestWithError:error];
        if (request)
        {
            self.proofUsed = YES;
        }
        return request;
    }
}

- (void)sendResourceRequest:(NSURLRequest *)request
                completion:(void (^)(NSURLResponse *, NSError *))completion
{
    NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.URLCache = nil;
    configuration.URLCredentialStorage = nil;
    configuration.HTTPCookieStorage = nil;
    configuration.HTTPShouldSetCookies = NO;
    configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    configuration.timeoutIntervalForRequest = 30;
    configuration.timeoutIntervalForResource = 60;
    MSALTestAppDPoPResponseDelegate *delegate = [[MSALTestAppDPoPResponseDelegate alloc] initWithCompletion:completion];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration
                                                         delegate:delegate
                                                    delegateQueue:nil];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request];
    if (!task)
    {
        [session finishTasksAndInvalidate];
        [delegate completeWithResponse:nil error:[self resourceError:@"Could not start the resource request."]];
        return;
    }
    [task resume];
}

- (NSError *)resourceError:(NSString *)message
{
    // Never propagate NSURLSession errors, response bodies, or headers into UI diagnostics.
    return [NSError errorWithDomain:MSIDErrorDomain code:MSIDErrorServerInvalidResponse
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

- (NSString *)resourceChallengeError:(NSHTTPURLResponse *)response
{
    NSString *challenge = [response valueForHTTPHeaderField:@"WWW-Authenticate"];
    if (!challenge.length || challenge.length > 4096 ||
        [challenge rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound ||
        [[challenge stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] hasSuffix:@","])
    {
        return nil;
    }
    NSRange prefix = [challenge rangeOfString:@"^[ \\t]*DPoP[ \\t]+"
                                     options:NSRegularExpressionSearch | NSCaseInsensitiveSearch];
    if (prefix.location == NSNotFound)
    {
        return nil;
    }
    static NSRegularExpression *parameter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        parameter = [NSRegularExpression regularExpressionWithPattern:
                     @"[ \\t]*([A-Za-z0-9!#$%&'*+.^_`|~-]+)[ \\t]*=[ \\t]*(?:\"((?:[^\"\\\\\\r\\n]|\\\\[\\x20-\\x7E])*)\"|([A-Za-z0-9!#$%&'*+.^_`|~-]+))[ \\t]*(?:,|$)"
                                                              options:0 error:nil];
    });
    NSUInteger offset = NSMaxRange(prefix);
    NSString *challengeError = nil;
    while (offset < challenge.length)
    {
        NSTextCheckingResult *match = [parameter firstMatchInString:challenge options:NSMatchingAnchored
                                                             range:NSMakeRange(offset, challenge.length - offset)];
        if (!match)
        {
            return nil;
        }
        NSString *name = [challenge substringWithRange:[match rangeAtIndex:1]];
        if ([name caseInsensitiveCompare:@"error"] == NSOrderedSame)
        {
            if (challengeError)
            {
                return nil;
            }
            NSRange value = [match rangeAtIndex:2];
            challengeError = [challenge substringWithRange:value.location == NSNotFound ? [match rangeAtIndex:3] : value];
        }
        offset = NSMaxRange(match.range);
    }
    return challengeError;
}

- (void)performResourceAttempt:(NSURLRequest *)request
                  accessToken:(NSString *)accessToken
                       signer:(MSIDAssymetricKeyPair *)signer
                      retried:(BOOL)retried
                   completion:(void (^)(NSInteger, NSUInteger, NSString *, NSError *))completion
{
    NSObject *callbackLock = [NSObject new];
    __block BOOL handled = NO;
    [self sendResourceRequest:request completion:^(NSURLResponse *response, NSError *requestError)
    {
        @synchronized(callbackLock)
        {
            if (handled)
            {
                return;
            }
            handled = YES;
        }
        NSHTTPURLResponse *httpResponse = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        NSInteger status = httpResponse.statusCode;
        if (requestError || !httpResponse)
        {
            completion(status, 1, nil, [self resourceError:@"Resource transport failed or returned no HTTP response."]);
            return;
        }
        if (![[self normalizedResourceURL:response.URL includeQuery:YES]
              isEqual:[self normalizedResourceURL:request.URL includeQuery:YES]] || (status >= 300 && status < 400))
        {
            completion(status, 1, nil, [self resourceError:@"Resource redirects or changed response targets are not allowed."]);
            return;
        }
        NSString *challengeError = [self resourceChallengeError:httpResponse];
        if ([challengeError isEqualToString:@"use_dpop_nonce"])
        {
            NSString *nonce = [httpResponse valueForHTTPHeaderField:@"DPoP-Nonce"];
            NSMutableCharacterSet *invalidNonce = [NSCharacterSet.controlCharacterSet mutableCopy];
            [invalidNonce formUnionWithCharacterSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            BOOL validNonce = nonce.length && nonce.length <= 1024 &&
                [nonce rangeOfCharacterFromSet:invalidNonce].location == NSNotFound;
            if (status == 401 && !retried && signer && validNonce)
            {
                NSError *proofError = nil;
                NSDictionary *headers = [self authorizationHeadersForToken:accessToken signer:signer nonce:nonce error:&proofError];
                if (!headers)
                {
                    completion(status, 1, challengeError, [self resourceError:@"Could not sign the resource nonce retry."]);
                    return;
                }
                NSMutableURLRequest *retry = [request mutableCopy];
                retry.allHTTPHeaderFields = headers;
                [self performResourceAttempt:retry accessToken:accessToken signer:signer retried:YES
                                  completion:^(NSInteger retryStatus, NSUInteger attempts, NSString *retryChallenge, NSError *retryError)
                {
                    completion(retryStatus, attempts + 1, retryChallenge, retryError);
                }];
                return;
            }
            completion(status, 1, challengeError, [self resourceError:@"Resource nonce challenge is unresolved."]);
            return;
        }
        completion(status, 1, challengeError, nil);
    }];
}

- (void)validateResourceWithCompletion:(void (^)(NSInteger, NSError *))completion
{
    NSError *error = nil;
    NSURLRequest *request = [self claimResourceRequestWithError:&error];
    if (!request)
    {
        completion(0, error);
        return;
    }
    [self performResourceAttempt:request accessToken:self.resourceAccessToken signer:self.resourceProofSigningKeyPair
                         retried:NO completion:^(NSInteger status, __unused NSUInteger attempts, __unused NSString *challenge, NSError *requestError)
    {
        completion(status, requestError);
    }];
}

- (MSIDAssymetricKeyPair *)ephemeralProofKeyPairWithError:(NSError **)error
{
    NSDictionary *attributes = @{(__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeRSA,
                                 (__bridge id)kSecAttrKeySizeInBits: @2048,
                                 (__bridge id)kSecAttrIsPermanent: @NO};
    SecKeyRef privateKey = SecKeyCreateRandomKey((__bridge CFDictionaryRef)attributes, NULL);
    SecKeyRef publicKey = privateKey ? SecKeyCopyPublicKey(privateKey) : NULL;
    MSIDAssymetricKeyPair *keyPair = publicKey ? [[MSIDAssymetricKeyPair alloc] initWithPrivateKey:privateKey
                                                                                    publicKey:publicKey privateKeyDict:@{}] : nil;
    if (privateKey)
    {
        CFRelease(privateKey);
    }
    if (publicKey)
    {
        CFRelease(publicKey);
    }
    if (!keyPair && error)
    {
        *error = [self resourceError:@"Could not create an ephemeral negative-case signing key."];
    }
    return keyPair;
}

- (MSALTestAppDPoPResourceResult *)resultForCase:(NSString *)caseName
                                      verdict:(MSALTestAppDPoPResourceVerdict)verdict
                                       status:(NSInteger)status
                                     attempts:(NSUInteger)attempts
                                       detail:(NSString *)detail
{
    MSALTestAppDPoPResourceResult *result = [MSALTestAppDPoPResourceResult new];
    result.caseName = caseName;
    result.verdict = verdict;
    result.statusCode = status;
    result.attempts = attempts;
    result.detail = detail;
    return result;
}

- (void)runBindingCase:(NSString *)caseName
          accessToken:(NSString *)accessToken
               signer:(MSIDAssymetricKeyPair *)signer
           completion:(void (^)(MSALTestAppDPoPResourceResult *))completion
{
    NSError *error = nil;
    NSDictionary *headers = signer ? [self authorizationHeadersForToken:accessToken signer:signer nonce:nil error:&error]
                                   : @{@"Authorization": [self getAuthorizationHeader:accessToken]};
    if (!headers)
    {
        completion([self resultForCase:caseName verdict:MSALTestAppDPoPResourceInconclusive status:0 attempts:0
                                detail:@"Could not sign the resource proof."]);
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:self.requestURL];
    request.HTTPMethod = self.httpMethod;
    request.allHTTPHeaderFields = headers;
    request.HTTPShouldHandleCookies = NO;
    request.timeoutInterval = 30;
    [self performResourceAttempt:request accessToken:accessToken signer:signer retried:NO
                      completion:^(NSInteger status, NSUInteger attempts, NSString *challenge, NSError *requestError)
    {
        MSALTestAppDPoPResourceVerdict verdict = MSALTestAppDPoPResourceInconclusive;
        NSString *detail = @"No unambiguous DPoP proof rejection.";
        if (requestError)
        {
            detail = requestError.localizedDescription;
        }
        else if (status >= 200 && status < 300)
        {
            verdict = MSALTestAppDPoPResourceAccepted;
            detail = @"HTTP 2xx.";
        }
        else if (![caseName isEqualToString:@"matching-key"] && status == 401 &&
                 [challenge isEqualToString:@"invalid_dpop_proof"])
        {
            verdict = MSALTestAppDPoPResourceRejected;
            detail = @"Explicit DPoP proof rejection.";
        }
        completion([self resultForCase:caseName verdict:verdict status:status attempts:attempts detail:detail]);
    }];
}

- (void)validateResourceBindingWithCompletion:(void (^)(NSArray<MSALTestAppDPoPResourceResult *> *))completion
{
    MSALTestAppDPoPResourceResult *notRunWrong = [self resultForCase:@"wrong-key" verdict:MSALTestAppDPoPResourceNotRun
                                                           status:0 attempts:0 detail:@"Acceptance prerequisites unavailable."];
    MSALTestAppDPoPResourceResult *notRunMissing = [self resultForCase:@"missing-proof" verdict:MSALTestAppDPoPResourceNotRun
                                                             status:0 attempts:0 detail:@"Acceptance prerequisites unavailable."];
    NSError *error = nil;
    NSURLRequest *request = self.bindingValidationEnabled ? [self claimResourceRequestWithError:&error] : nil;
    if (!request)
    {
        completion(@[[self resultForCase:@"matching-key" verdict:MSALTestAppDPoPResourceInconclusive status:0 attempts:0
                                   detail:@"Enable binding acceptance and acquire a fresh resource-enabled DPoP result."],
                     notRunWrong, notRunMissing]);
        return;
    }
    // Snapshot A and the opaque AT. Neither the negative signer nor a nonce mutates req_cnf.
    MSIDAssymetricKeyPair *boundKey = self.keyPair;
    NSString *accessToken = self.resourceAccessToken;
    [self runBindingCase:@"matching-key" accessToken:accessToken signer:boundKey completion:^(MSALTestAppDPoPResourceResult *matching)
    {
        if (matching.verdict != MSALTestAppDPoPResourceAccepted)
        {
            completion(@[matching, notRunWrong, notRunMissing]);
            return;
        }
        MSIDAssymetricKeyPair *wrongKey = [self ephemeralProofKeyPairWithError:nil];
        if (!wrongKey || [wrongKey.kid isEqualToString:boundKey.kid])
        {
            completion(@[matching, [self resultForCase:@"wrong-key" verdict:MSALTestAppDPoPResourceInconclusive status:0 attempts:0
                                               detail:@"A distinct ephemeral negative-case key is unavailable."], notRunMissing]);
            return;
        }
        [self runBindingCase:@"wrong-key" accessToken:accessToken signer:wrongKey completion:^(MSALTestAppDPoPResourceResult *wrong)
        {
            [self runBindingCase:@"missing-proof" accessToken:accessToken signer:nil completion:^(MSALTestAppDPoPResourceResult *missing)
            {
                completion(@[matching, wrong, missing]);
            }];
        }];
    }];
}

+ (NSString *)bindingSummaryForResults:(NSArray<MSALTestAppDPoPResourceResult *> *)results
{
    BOOL passed = results.count == 3 && results[0].verdict == MSALTestAppDPoPResourceAccepted &&
        results[1].verdict == MSALTestAppDPoPResourceRejected && results[2].verdict == MSALTestAppDPoPResourceRejected;
    BOOL failed = results.count == 3 && results[0].verdict == MSALTestAppDPoPResourceAccepted &&
        (results[1].verdict == MSALTestAppDPoPResourceAccepted || results[2].verdict == MSALTestAppDPoPResourceAccepted);
    NSString *verdict = @"INCONCLUSIVE";
    if (passed)
    {
        verdict = @"PASS";
    }
    else if (failed)
    {
        verdict = @"FAIL";
    }
    NSMutableArray *lines = [NSMutableArray arrayWithObject:
                            [NSString stringWithFormat:@"DPoP API acceptance: %@ (configured endpoint observations; issuer binding is not verified).", verdict]];
    for (MSALTestAppDPoPResourceResult *result in results)
    {
        NSArray *labels = @[@"inconclusive", @"accepted", @"rejected", @"not run"];
        [lines addObject:[NSString stringWithFormat:@"%@: %@; HTTP %ld; requests %lu. %@", result.caseName,
                          labels[result.verdict], (long)result.statusCode, (unsigned long)result.attempts, result.detail]];
    }
    return [lines componentsJoinedByString:@"\n"];
}

@end
