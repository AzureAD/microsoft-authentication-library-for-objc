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

* For preview caller-key DPoP acquisition with browser-based External ID, see [Caller-key DPoP with browser-based CIAM](docs/browser-ciam-dpop.md).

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

This project has adopted the [Microsoft Open Source Code of Conduct](https://opensource.microsoft.com/codeofconduct/). For more information see the [Code of Conduct FAQ](https://opensource.microsoft.com/codeofconduct/faq/) or contact [opencode@microsoft.com](mailto:opencode@microsoft.com) with any additional questions or comments.

### DPoP testing branch

`fidelianawar/dpop-testing` combines the MSAL and browser-based CIAM feature code with its published Common dependency. The existing iOS and Mac test apps offer **Bearer**, **PoP** and **DPoP**; their ordinary token-result display is preserved.

| Built-in profile | Behavior |
| --- | --- |
| **DPoP Broker (iOS)** / **DPoP Broker (Mac)** | Acquisition only, using the existing platform-specific test-app registration and redirect. No resource request. |
| **DPoP Graph (iOS binding check)** / **DPoP Graph (Mac binding check)** | Opt-in `GET https://graph.microsoft.com/v1.0/me` with matching-key, wrong-key and missing-proof observations. Select `User.Read`. |

These public test profiles are included in the repository; no personal settings header, account or tenant is required to build them. Select your approved authority and test account in the existing UI. The UI's **DPoP** selection supplies `token_type=DPoP` and an encoded `req_cnf` using an RSA-2048 key owned by the test client. That key is ephemeral, remains in memory, and is reused for interactive and silent requests while the same DPoP profile remains selected. Switching to another DPoP profile or restarting the caller creates a new key. The helper uses the synchronized branch's existing `MSALAuthenticationSchemeDPoP` confirmation API and result validation; the key and resource signer belong only to the test client.

1. In Xcode, use `MSAL.xcworkspace` for standalone client tests. For the complete Broker checkout, use only its `ADAuthenticationBroker.xcworkspace`, which already includes MSAL. Run **ADBTestApp**, then **MSAL Test App (iOS)** on the approved device. On Mac, use **ADBMacOSTestApp** and **MSAL Test App (Mac)** with the intended receiver configured.
2. Select the matching platform profile, authority, scopes and **DPoP**, then acquire interactively. Select the returned account to exercise silent acquisition. A silent result can come from cache; fresh issuance and Broker-cache provenance need separate observation.
3. Use the existing Mac **XPC Mode** control for explicitly selected XPC routes. Its default does not automatically qualify XPC. An SSO test requires an effective managed SSO configuration selecting the intended installed receiver; an installed app alone is insufficient.

The test client uses normal SDK routing. It does not force any flight, capability, Broker route or test slice. Shipping rollout gates and service eligibility still apply. The synchronized source includes browser CIAM and JS bridge support, but those routes require their own approved authority or browser host; the DPoP selector alone does not establish an end-to-end pass for them.

For resource-enabled profiles the caller keeps the access token raw in `Authorization: DPoP <AT>` and signs a separate fresh RS256 proof. The helper observes HTTP headers only, refuses redirects, disables cookies, credential storage and response caching, and can retry a resource `use_dpop_nonce` challenge once with a fresh proof. A nonce never changes the original acquisition confirmation.

Resource output is bounded and appended only to its corresponding result. The generic binding harness reports a pass only for explicit DPoP `invalid_dpop_proof` rejections. Graph may instead return `invalid_token` for a wrong key or `invalid_request` for a missing proof; those remain **inconclusive** under this conservative criterion. These observations do not verify the issuer signature or JWT `cnf.jkt`; no token or proof is exported to a decoder.

The restored `MSALTestAppDPoPSchemeTests` run in the existing iOS and Mac unit-test targets and use ephemeral keys, an in-memory cache data source and fake HTTP transport. They cover result isolation, binding/type rejection, proof signatures, nonce retry and transport failure completion. They do not prove native Keychain persistence or live service enforcement. **This branch was checked statically only; build and run the test schemes in Xcode before relying on it.**

## Security library

This library controls how users sign-in and access services. We recommend you always take the latest version of our library in your app when possible. We use [semantic versioning](http://semver.org), so you can control the risk associated with updating your app. As an example, always downloading the latest minor version number (e.g. x.*y*.x) ensures you get the latest security and feature enhancements, but our API surface remains the same. You can always see the latest version and release notes under the Releases tab of GitHub.

### Security reporting

If you find a security issue with our libraries or services please report it to [secure@microsoft.com](mailto:secure@microsoft.com) with as much detail as possible. Your submission may be eligible for a bounty through the [Microsoft Bounty](http://aka.ms/bugbounty) program. Please do not post security issues to GitHub Issues or any other public site. We will contact you shortly upon receiving the information. We encourage you to get notifications of when security incidents occur by visiting [this page](https://technet.microsoft.com/en-us/security/dd252948) and subscribing to Security Advisory Alerts.


## License

Copyright © Microsoft Corporation.  All rights reserved. Licensed under the MIT License (the “License”).
