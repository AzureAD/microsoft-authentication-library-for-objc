# Preview: Caller-key DPoP with browser-based CIAM

`MSALAuthenticationSchemeDPoP` requests an access token bound to a public key confirmation supplied by the application. It works with the standard `MSALPublicClientApplication` browser-based interactive and silent APIs and an `MSALCIAMAuthority`.

Direct acquisition requires the SDK's `enable_dpop_acquisition_parity` feature flight, which is **off by default**, and a CIAM service configuration that supports caller-confirmation acquisition. This flight is SDK-managed; there is no public application setting to enable it. With the flight disabled, interactive acquisition fails and silent acquisition returns interaction-required when no matching cached token is available. Existing matching cache hits remain usable.

The application owns the key lifecycle and resource-request proofs. MSAL accepts the public confirmation, preserves its original encoding, and returns the raw bound access token. This API takes no private key and performs no signing.

## Supply the public confirmation

The `req_cnf` value is base64url-encoded JSON containing a nonblank string `kid` for the caller-owned key. For example, `{"kid":"Key-X"}` encodes as `eyJraWQiOiJLZXktWCJ9`. Supply the confirmation required by your service and reuse it for requests using the same key.

```objc
NSError *error = nil;
MSALAuthenticationSchemeDPoP *scheme =
    [[MSALAuthenticationSchemeDPoP alloc] initWithRequestConfirmation:encodedConfirmation
                                                               error:&error];
if (!scheme)
{
    // Handle the invalid confirmation.
    return;
}
```

Initialization rejects malformed or blank confirmations. The error uses `MSALErrorDomain`, `MSALErrorInternal`, and `MSALInternalErrorInvalidParameter` under `MSALInternalErrorCodeKey`; it omits the supplied confirmation.

## Acquire interactively

Use an application configured with your CIAM authority, registered redirect URI, and client ID. Pass your API scopes and the view controller that presents authentication.

```objc
MSALWebviewParameters *webviewParameters =
    [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:viewController];
MSALInteractiveTokenParameters *parameters =
    [[MSALInteractiveTokenParameters alloc] initWithScopes:scopes
                                         webviewParameters:webviewParameters];
parameters.authenticationScheme = scheme;

[application acquireTokenWithParameters:parameters
                        completionBlock:^(MSALResult *result, NSError *error)
{
    if (!result)
    {
        // Handle the acquisition error.
        return;
    }

    // Retain result.account for subsequent silent requests.
}];
```

CIAM uses its browser route, not broker authentication. The enabled acquisition path sends the caller confirmation with authorization and code redemption while retaining PKCE.

## Acquire silently

```objc
MSALSilentTokenParameters *parameters =
    [[MSALSilentTokenParameters alloc] initWithScopes:scopes account:account];
parameters.authenticationScheme = scheme;

[application acquireTokenSilentWithParameters:parameters
                              completionBlock:^(MSALResult *result, NSError *error)
{
    if (!result)
    {
        if ([error.domain isEqualToString:MSALErrorDomain]
            && error.code == MSALErrorInteractionRequired)
        {
            // Start the interactive flow above with the same scheme.
        }
        return;
    }

    // Use the raw bound token and the caller's resource proof.
}];
```

Silent acquisition selects a cached access token by authority, account, scopes, token type, and exact key identifier. With acquisition enabled, a cache miss can use an eligible refresh token to request a DPoP token for the selected caller key. Changing the key does not reuse an access token bound to the previous key.

## Use the result

`result.accessToken` contains the raw access token. `result.authenticationScheme` is `DPoP`, and `result.authorizationHeader` is `DPoP <access-token>`. The application supplies any separate DPoP proof header required by the resource; the authorization header alone does not provide that proof.

MSAL rejects a returned token with a missing access token, a different token type, or a different key association. A matching issuer echo of the key identifier is optional; when absent, the requested key association is retained by the token factory. If the token endpoint returns `use_dpop_nonce` or `invalid_dpop_proof`, acquisition ends with the original OAuth error preserved. MSAL does not create a token-endpoint proof, retry with a different scheme, or downgrade to Bearer.

This feature applies to browser-based CIAM acquisition. Native authentication APIs are unchanged.
