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

#import "MSALAuthenticationSchemeDPoP+Internal.h"
#import "MSALAuthScheme.h"
#import "MSALErrorConverter.h"
#import "MSIDAuthenticationSchemeDPoP.h"
#import "MSIDAccessToken.h"
#import "MSIDOAuth2Constants.h"
#import "NSString+MSIDExtensions.h"

@interface MSALAuthenticationSchemeDPoP ()

@property (nonatomic) MSIDAuthenticationSchemeDPoP *msidScheme;

@end

@implementation MSALAuthenticationSchemeDPoP

- (nullable instancetype)initWithRequestConfirmation:(NSString *)requestConfirmation
                                              error:(NSError * _Nullable __autoreleasing * _Nullable)error
{
    self = [super init];
    if (self)
    {
        _msidScheme = [[MSIDAuthenticationSchemeDPoP alloc] initWithSchemeParameters:@{
            MSID_OAUTH2_TOKEN_TYPE: MSID_OAUTH2_DPOP,
            MSID_OAUTH2_REQUEST_CONFIRMATION: requestConfirmation ?: @""
        }];
        if (!_msidScheme)
        {
            NSError *validationError = nil;
            MSIDFillAndLogError(&validationError, MSIDErrorInvalidDeveloperParameter,
                               @"DPoP requestConfirmation must encode a JSON object with a nonblank string kid.", nil);
            if (error)
            {
                *error = [MSALErrorConverter msalErrorFromMsidError:validationError];
            }
            return nil;
        }

        _scheme = MSALAuthSchemeDPoP;
    }

    return self;
}

- (NSString *)requestConfirmation
{
    return self.msidScheme.schemeParameters[MSID_OAUTH2_REQUEST_CONFIRMATION];
}

- (NSString *)authenticationScheme
{
    return MSALParameterStringForAuthScheme(self.scheme);
}

- (nullable MSIDAuthenticationScheme *)createMSIDAuthenticationSchemeWithParams:(nullable NSDictionary *)params
{
    return [[MSIDAuthenticationSchemeDPoP alloc] initWithSchemeParameters:params];
}

- (NSDictionary *)getSchemeParameters:(nullable __unused MSIDDevicePopManager *)popManager
{
    return self.msidScheme.schemeParameters;
}

- (nullable NSString *)getClientAccessToken:(MSIDAccessToken *)accessToken
                                 popManager:(nullable MSIDDevicePopManager *)popManager
                                      error:(NSError **)error
{
    NSString *clientAccessToken = nil;
    if (![self prepareForResultWithAccessToken:accessToken
                                    popManager:popManager
                                 correlationId:nil
                             clientAccessToken:&clientAccessToken
                                         error:error])
    {
        return nil;
    }
    return clientAccessToken;
}

- (nullable instancetype)prepareForResultWithAccessToken:(nullable MSIDAccessToken *)accessToken
                                              popManager:(nullable __unused MSIDDevicePopManager *)popManager
                                           correlationId:(nullable NSUUID *)correlationId
                                       clientAccessToken:(NSString * _Nullable * _Nonnull)clientAccessToken
                                                   error:(NSError * _Nullable * _Nullable)error
{
    *clientAccessToken = nil;
    if ([NSString msidIsStringNilOrBlank:accessToken.accessToken])
    {
        MSIDFillAndLogError(error, MSIDErrorServerInvalidResponse, @"DPoP result is missing an access token.", correlationId);
        return nil;
    }

    if (![self.msidScheme matchAccessTokenKeyThumbprint:accessToken])
    {
        MSIDFillAndLogError(error, MSIDErrorServerInvalidResponse,
                           @"DPoP access token type or key binding does not match the request.", correlationId);
        return nil;
    }

    *clientAccessToken = accessToken.accessToken;
    return self;
}

- (NSString *)getAuthorizationHeader:(NSString *)accessToken
{
    return [NSString stringWithFormat:@"%@ %@", self.authenticationScheme, accessToken];
}

@end
