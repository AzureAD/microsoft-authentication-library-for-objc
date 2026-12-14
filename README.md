Microsoft Authentication Library for iOS and macOS
=====================================

> **CocoaPods Trunk notice**
>
> **CocoaPods:** CocoaPods Trunk is scheduled to become read-only on December 2, 2026. Existing published CocoaPods packages and versions will remain available, but new MSAL Objective-C package versions can no longer be published through public CocoaPods Trunk once it becomes read-only. Existing CocoaPods integrations should continue working, while future MSAL releases may no longer be distributed through public Trunk. Private CocoaPods spec repositories are not directly affected. We recommend [Swift Package Manager](#using-swift-packages) for future dependency updates.
>
> For more information about CocoaPods Trunk, see its [read-only plan](https://blog.cocoapods.org/CocoaPods-Specs-Repo/). For MSAL installation options, see [MSAL Objective-C installation and configuration](https://learn.microsoft.com/en-us/entra/msal/objc/install-and-configure-msal).

| Documentation                  | Code Samples      | Library Reference | Support | Feedback|
|-------------------------------|---------------------------|-------------------|---------|----------|
| [MSAL iOS and macOS documentation](https://learn.microsoft.com/en-us/entra/msal/objc/) | &#8226;  [Microsoft Entra ID (workforce samples)](https://learn.microsoft.com/en-us/entra/identity-platform/sample-v2-code?tabs=framework#ios)<br/>&#8226; [Microsoft Entra External ID (customer samples)](https://learn.microsoft.com/en-us/entra/external-id/customers/samples-ciam-all?tabs=apptype#mobile)          | [ SDK reference](https://azuread.github.io/microsoft-authentication-library-for-objc/)             | [Get support](README.md#community-help-and-support) | [Feedback](https://forms.office.com/r/xuBV0CzEih) |

> ⚠️ **MSAL 2.x Released with Breaking Changes**  
> Review the [MSAL 2.x for iOS/macOS – Major Release Announcement & Migration Guide](docs/MSAL_2x_Migration_Guide.md) for a complete overview of the changes and step-by-step migration instructions.

The Microsoft Authentication Library (MSAL) for iOS and macOS is an auth SDK that can be used to seamlessly integrate authentication into your apps using industry standard OAuth2 and OpenID Connect. It allows you to sign in users or apps with Microsoft identities. These identities include Microsoft Entra ID work and school accounts, personal Microsoft accounts, social accounts, and customer accounts. 

Using MSAL for iOS and macOS, you can acquire security tokens from the Microsoft identity platform to authenticate users and access secure web APIs for their applications. The library supports multiple authentication scenarios, such as single sign-on (SSO), Conditional Access, and brokered authentication. 

#### Native authentication support in MSAL

MSAL iOS and macOS also provides native authentication APIs that allow applications to implement a native experience with end-to-end customizable flows in their applications. With native authentication, users are guided through a rich, native, sign-up and sign-in journey without leaving the app. The native authentication feature is available for mobile (iOS) and desktop (macOS) apps on [External ID for customers](https://learn.microsoft.com/en-us/entra/external-id/customers/concept-native-authentication). It is recommended to always use the most up-to-date version of the SDK.

## Get started

To use MSAL iOS and macOS in your application, you need to register your application in the Microsoft Entra Admin center and configure your project. Since the SDK supports both browser-delegated and native authentication experiences, follow the steps in the one of these quickstarts based on your scenario.

* For browser-delegated authentication scenarios, refer to the quickstart, [Sign in users and call Microsoft Graph from an iOS or macOS app](https://learn.microsoft.com/en-us/entra/identity-platform/quickstart-mobile-app-ios-sign-in).

* For native authentication scenarios, refer to the Microsoft Entra External ID sample guides, for [iOS sample app](https://learn.microsoft.com/en-us/entra/external-id/customers/how-to-run-native-authentication-sample-ios-app) or [macOS sample app](https://learn.microsoft.com/en-us/entra/external-id/customers/how-to-run-native-authentication-sample-macos-app)

## Migrate from ADAL Objective-C

The Azure Active Directory Authentication Library (ADAL) for Objective-C has been deprecated effective June 2023. Follow the [ADAL to MSAL migration guide for iOS and macOS](https://learn.microsoft.com/en-us/entra/msal/objc/migrate-objc-adal-msal) to avoid putting your app's security at risk.


## Quick sample

#### Swift
```swift
let config = MSALPublicClientApplicationConfig(clientId: "<your-client-id-here>")
let scopes = ["your-scope1-here", "your-scope2-here"]
        
if let application = try? MSALPublicClientApplication(configuration: config) {
            
	let viewController = ... // Pass a reference to the view controller that should be used when getting a token interactively
	let webviewParameters = MSALWebviewParameters(authPresentationViewController: viewController)
	
	let interactiveParameters = MSALInteractiveTokenParameters(scopes: scopes, webviewParameters: webviewParameters)
	application.acquireToken(with: interactiveParameters, completionBlock: { (result, error) in
                
	guard let authResult = result, error == nil else {
		print(error!.localizedDescription)
		return
	}
                
	// Get access token from result
	let accessToken = authResult.accessToken
                
	// You'll want to get the account identifier to retrieve and reuse the account for later acquireToken calls
	let accountIdentifier = authResult.account.identifier
	})
}
else {
	print("Unable to create application.")
}
```

#### Objective-C
```obj-c
NSError *msalError = nil;
    
MSALPublicClientApplicationConfig *config = [[MSALPublicClientApplicationConfig alloc] initWithClientId:@"<your-client-id-here>"];
NSArray<NSString *> *scopes = @[@"your-scope1-here", @"your-scope2-here"];
    
MSALPublicClientApplication *application = [[MSALPublicClientApplication alloc] initWithConfiguration:config error:&msalError];
    
MSALViewController *viewController = ...; // Pass a reference to the view controller that should be used when getting a token interactively
MSALWebviewParameters *webParameters = [[MSALWebviewParameters alloc] initWithAuthPresentationViewController:viewController];
    
MSALInteractiveTokenParameters *interactiveParams = [[MSALInteractiveTokenParameters alloc] initWithScopes:scopes webviewParameters:webParameters];
[application acquireTokenWithParameters:interactiveParams completionBlock:^(MSALResult *result, NSError *error) {
    if (!error)
    {
        // You'll want to get the account identifier to retrieve and reuse the account
        // for later acquireToken calls
        NSString *accountIdentifier = result.account.identifier;
            
        NSString *accessToken = result.accessToken;
    }
    else
    {
        // Check the error
    }
}];
```

## Master branch deprecation

The master branch has been copied over to main branch. The master branch will contain updates only until version 1.2.14, for further releases please refer to 'main' branch instead of 'master'.

## Installation

### Using CocoaPods

> **Deprecated:** MSAL's CocoaPods installation option is deprecated. Use [Swift Packages](#using-swift-packages) for future updates.

**For browser-delegated authentication:**

You can use [CocoaPods](http://cocoapods.org/) to install `MSAL` by adding it to your `Podfile` under target:

```
use_frameworks!
 
target 'your-target-here' do
	pod 'MSAL'
end
```

**For native-authentication:**

To use the native authentication capabilities provided by MSAL in your iOS or macOS application, you need to specify `native-auth` as subspec for the `MSAL` dependency as follows:

```
use_frameworks!
 
target 'your-target-here' do
	pod 'MSAL/native-auth'
end
```

Note: If you're using the `native-auth` subspec, you must include the `use_frameworks!` setting in your `Podfile`.

### Using Carthage

You can use [Carthage](https://github.com/Carthage/Carthage) to install `MSAL` by adding it to your `Cartfile`: 

```
github "AzureAD/microsoft-authentication-library-for-objc" "main"
```
### Using Swift Packages

You can add `MSAL` as a [swift package dependency](https://developer.apple.com/documentation/swift_packages/distributing_binary_frameworks_as_swift_packages).
For MSAL version 1.1.14 and above, distribution of MSAL binary framework as a Swift package is available.

1. For your project in Xcode, click File → Swift Packages → Add Package Dependency...
2. Choose project to add dependency in
3. Enter : https://github.com/AzureAD/microsoft-authentication-library-for-objc as the package repository URL
4. Choose package options with :
    1. Rules → Branch : main (For latest MSAL release)
    2. Rules → Version → Exact : [release version >= 1.1.14] (For a particular release version)

For any issues, please check if there is an outstanding SPM/Xcode bug.
Workarounds for some bugs we encountered :
* If you have a plugin in your project you might encounter [CFBundleIdentifier collision. Each bundle must have a unique bundle identifier](https://github.com/AzureAD/microsoft-authentication-library-for-objc/issues/737#issuecomment-767311138) error. [Workaround](https://github.com/AzureAD/microsoft-authentication-library-for-objc/issues/737#issuecomment-767990771)
* While archiving, error : “IPA processing failed” UserInfo={NSLocalizedDescription=IPA processing failed}. [Workaround](https://github.com/AzureAD/microsoft-authentication-library-for-objc/issues/737#issuecomment-767990771)
* For a macOS app, “Command CodeSign failed with a nonzero exit code” error. [Workaround](https://github.com/AzureAD/microsoft-authentication-library-for-objc/issues/737#issuecomment-770056675)

### Manually

If you choose to manually integrate MSAL for iOS and macOS into your Xcode project, follow the guidance in the official documentation on how to [add package dependencies to your application](https://developer.apple.com/documentation/xcode/adding-package-dependencies-to-your-app#Add-a-package-dependency).

## Using Git Submodule

If your project is managed in a git repository you can include MSAL as a git submodule. First check the GitHub Releases Page for the latest release tag. Replace <latest_release_tag> with that version.

* `git submodule add https://github.com/AzureAD/microsoft-authentication-library-for-objc msal`
* `cd msal`
* `git checkout tags/<latest_release_tag>`
* `git submodule update --init --recursive`
* `cd ..`
* `git add msal`
* `git commit -m "Use MSAL git submodule at <latest_release_tag>"`
* `git push`

## Next steps

After installation, please follow the official [MSAL iOS and macOS documentation](https://learn.microsoft.com/en-us/entra/msal/objc/) on Microsoft Learn to complete the following steps:

* [Configure your project to use MSAL](https://learn.microsoft.com/en-us/entra/msal/objc/install-and-configure-msal#configuring-your-project-to-use-msal)
* [Configure authority for different identities](https://learn.microsoft.com/en-us/entra/msal/objc/configure-authority)
* [Configure redirect URIs](https://learn.microsoft.com/en-us/entra/msal/objc/redirect-uris-ios)
* [Acquire tokens](https://learn.microsoft.com/en-us/entra/msal/objc/acquire-tokens)

For more information on common usage patterns, error handling and debugging, logging, telemetry, and other library functionalities, please refere to the official [MSAL iOS and macOS documentation](https://learn.microsoft.com/en-us/entra/msal/objc/).

## Supported Versions

**iOS** - MSAL supports iOS 17 and above.

**macOS** - MSAL supports macOS 14 and above.

## Community help and support

We use [Stack Overflow](http://stackoverflow.com/questions/tagged/msal) with the community to provide support. We highly recommend you ask your questions on Stack Overflow first and browse existing issues to see if someone has asked your question before. 

If you find a bug or have a feature request, please raise the issue on [GitHub Issues](../../issues). 

To provide a recommendation, visit our [User Voice page](https://feedback.azure.com/forums/169401-azure-active-directory).

## Submit feedback

We'd like your thoughts on this library. Please complete [this short survey.](https://forms.office.com/r/xuBV0CzEih)

## Contribute

We enthusiastically welcome contributions and feedback. You can clone the repo and start contributing now.

### Caller-key DPoP validation

The existing iOS and macOS test apps include a test-only **DPoP** scheme selector. Set `dpopValidateResource` to `NO` in a profile for Broker-only acquisition: no resource URL is required, the returned token's type/key association is still validated, and no resource proof or additional API request is generated. DPoP uses the same result details as Bearer and PoP, including the access-token hash and existing metadata.

Resource validation remains enabled by default for existing profiles. Add `dpopRequestUrl` (an approved HTTPS API that validates DPoP) and optionally `dpopHttpMethod` (defaults to `GET`). The helper keeps the access token opaque and raw in `Authorization: DPoP <AT>` and signs a separate fresh `DPoP` proof JWT with `ath`, method, and normalized target URL. It never wraps the AT in a legacy SHR.

The test app calls the normal interactive/silent MSAL acquire APIs without a device-information or SSO-only capability preflight. Transport selection and fail-closed behavior belong to the companion Common/Broker implementation: iOS uses normal Broker SSO/URL selection when that routing change is included; the updated Common implementation also supports capability-gated caller-key DPoP over macOS XPC. Common transport support does not automatically select XPC in the test app: the macOS app passes its selected XPC mode to both interactive and silent acquisition. There is no local RT or Bearer downgrade. Use compatible receivers with their normal caller-key DPoP rollout enabled; the helper does not force receiver gates.

Each resource-enabled result can run one resource validation or one acceptance batch. A resource attempt may answer a `401` DPoP `use_dpop_nonce` challenge once, using a bounded `DPoP-Nonce` value and a freshly signed proof (`jti` and current `iat`) with the same AT and signer. Nonces stay within that exact target/attempt, never reach Broker/PRT requests, and are not shared across acceptance cases or acquisitions. Redirects and changed response targets are rejected without forwarding credentials. Cookies, credential storage, and response caching are disabled. Repeated/missing/invalid nonce challenges are inconclusive, not success.

This is not a public MSAL constructor/proof API, a token-endpoint DPoP retry implementation, or OneAuth OS-user key discovery/recovery validation.

#### Prepared enforcing-endpoint acceptance path

Keep the personal Broker-only profile unchanged (`dpopValidateResource=NO`). In a **separate local resource profile**, extend an already-approved client/authority/scope configuration with:

```objc
@"dpopValidateResource": @YES,
@"dpopValidateBinding": @YES,
@"dpopRequestUrl": @"https://api.example.invalid/dpop/validate",
@"dpopHttpMethod": @"GET"
```

Replace the illustrative `.invalid` URL with the approved enforcing endpoint; no live endpoint, client ID, or tenant is shipped in this example. The endpoint must be safe to call repeatedly, require no redirects, validate the actual issuer token's key binding (not merely the proof signature), and return:

| Case (same acquired AT) | Expected observation |
| --- | --- |
| Matching key A | HTTP 2xx, after at most one resource nonce retry |
| Wrong ephemeral key B | HTTP 401 with `WWW-Authenticate: DPoP error="invalid_dpop_proof"`, after at most one nonce retry using B |
| No proof | HTTP 401 with the same explicit proof-error challenge; the AT is still sent, but no `DPoP` header |

`req_cnf` remains bound to A throughout; B is an in-memory nonpersistent RSA key used only for the negative attempt. A failed positive baseline skips both negatives. Unexpected negative 2xx responses fail acceptance. Generic `invalid_token`, Bearer challenges, unrelated 4xx/5xx, network errors, and unresolved nonce challenges are inconclusive; they are not counted as binding rejection. A missing-proof request that only gets `use_dpop_nonce` is likewise inconclusive, since adding a proof would invalidate that negative case. This conservative harness expects a single well-formed DPoP challenge; ambiguous/mixed challenges are not proof of enforcement.

1. Use approved, provisioned client/receiver builds containing the companion Common/Broker routing and issuance changes. For an SSO route, verify an active deployed SSO configuration. For macOS XPC validation, explicitly select the intended XPC mode in the test app and verify a compatible installed receiver with caller-key DPoP capability enabled. Keep pressure testing disabled for this acceptance batch; qualify it separately. Unsigned build checks and mocked flights do not install or enable a provider, and Common XPC support alone does not demonstrate signed live XPC qualification.
2. Open `MSAL.xcworkspace`, select `MSAL Test App (Mac)` or `MSAL Test App (iOS)`, choose the separate resource profile and **DPoP**, and acquire interactively. The existing result view automatically runs the batch and reports only case/verdict, HTTP status, request count, and bounded diagnostics. Repeat via silent acquisition with a fresh result.
3. Keep production rollout and local validation separate. Do not publish local client/profile values or force-on receiver gates. With support unavailable, acquisition must fail explicitly rather than downgrade.

`MSALTestAppDPoPSchemeTests` uses synthetic tokens, ephemeral keys and in-memory HTTP fixtures. Its cache round-trip case saves a token through the Common cache accessor backed by `MSIDTestCacheDataSource`, reopens an accessor over that same in-memory data source, projects both fresh and cached results through MSAL, and verifies each proof's RSA signature and trusted token-to-key association independently of the request headers. These cases prove **synthetic resource enforcement and in-memory cache-accessor integration**, not native Keychain persistence, live eSTS/API or signing-entitlement qualification. Run them in the existing Mac/iOS unit-test targets. Full suites remain `python3 build.py --no-clean --targets macFramework` and `python3 build.py --no-clean --targets iosFramework` on a coordinated host.

Resource observations complete after HTTP headers and cancel response bodies.
They evaluate status and protocol headers; redirects remain rejected.

**Live eSTS key binding has NOT been demonstrated by this harness implementation or by the earlier resource 401 nonce challenge.** Actual acceptance requires the approved tenant/client/scopes, a compatible deployed receiver and issuer issuance profile, a successful matching-key baseline, both explicit negative rejections, and service-side confirmation that the API compared the proof key with the issuer-validated token binding. The UI deliberately labels issuer binding as unverified. No AT claims are parsed on the client; no token, proof, nonce, private key, or real identifier is included in acceptance diagnostics. Replay enforcement and OneAuth integration require separate validation.

This project has adopted the [Microsoft Open Source Code of Conduct](https://opensource.microsoft.com/codeofconduct/). For more information see the [Code of Conduct FAQ](https://opensource.microsoft.com/codeofconduct/faq/) or contact [opencode@microsoft.com](mailto:opencode@microsoft.com) with any additional questions or comments.

## Security library

This library controls how users sign-in and access services. We recommend you always take the latest version of our library in your app when possible. We use [semantic versioning](http://semver.org), so you can control the risk associated with updating your app. As an example, always downloading the latest minor version number (e.g. x.*y*.x) ensures you get the latest security and feature enhancements, but our API surface remains the same. You can always see the latest version and release notes under the Releases tab of GitHub.

### Security reporting

If you find a security issue with our libraries or services please report it to [secure@microsoft.com](mailto:secure@microsoft.com) with as much detail as possible. Your submission may be eligible for a bounty through the [Microsoft Bounty](http://aka.ms/bugbounty) program. Please do not post security issues to GitHub Issues or any other public site. We will contact you shortly upon receiving the information. We encourage you to get notifications of when security incidents occur by visiting [this page](https://technet.microsoft.com/en-us/security/dd252948) and subscribing to Security Advisory Alerts.


## License

Copyright © Microsoft Corporation.  All rights reserved. Licensed under the MIT License (the “License”).
