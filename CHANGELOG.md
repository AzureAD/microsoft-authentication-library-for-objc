#TBD

* Preserve the selected DPoP token type and caller confirmation when extra token parameters are supplied through the updated IdentityCore dependency.
* Consume the default-off caller-key DPoP acquisition-parity flight for local interactive acquisition, caller-selected refresh-token policy and configured fallback while preserving token/key validation.
* Support caller-key DPoP on eligible, explicitly selected macOS XPC Broker routes through the updated IdentityCore dependency, preserving token binding and the configured acquisition policy.
* Use one internal result-preparation contract for all authentication schemes, allowing caller-key DPoP results to retain the raw access token without SDK-managed signing.
* Reject authentication-scheme construction failures consistently in silent and interactive token acquisition.
* Update IdentityCore to preserve caller-key DPoP Broker cache isolation and return interaction-required when silent acquisition needs an interactive Broker route.
* Add an experimental EEID SAS client and a Legacy/EEID selector to the iOS MFA sample. Legacy remains the default. The two clients use separate registration and push state. Both can skip the initial challenge lookup for complete enhanced pushes and still submit decisions to SAS.
* Add host-provided App Lock verification for experimental MFA approvals. Legacy SAS or the app can require fresh verification; denial skips it. The iOS sample supports biometrics or device passcode.
* Implement the concrete legacy SAS client for experimental MFA enrollment, V2 push-token validation, pending-request discovery, enhanced-push challenges, and approval/denial. Validate service endpoints and XML responses, cache endpoint discovery in memory, and use global activated/previous tokens for legacy polling.
* Share SAS activation/validation XML parsing across clients. Require activation identity, a valid Base32 secret, and a nonempty validation account name. Reject unexpected SOAP and PhoneApp roots, preserve optional activation routing metadata, and accept absent or empty deprecated group keys in legacy enrollment and discovery.
* Distinguish experimental MFA transport timeouts and known connectivity failures with bounded private diagnostics, without retaining raw error metadata or changing public classifiers.
* Check cancellation before sending experimental MFA Graph and SAS requests. Once submitted, await the response even if the caller cancels, so confirmed Graph deletions and validated SAS results are reconciled.
* Implement shared experimental MFA networking through MSIDHttpRequest: Graph deletion, endpoint validation, and SAS wire helpers; concrete SAS clients remain separate.
* Implement experimental MFA Keychain state storage using the isolated `com.microsoft.msal.mfa.v1` service, independent of network clients.
* Use the registered lowercase `pop` JOSE `typ` for signed proof-of-possession access-token wrappers; the `Pop` authorization-scheme name remains unchanged.
- Preserve sanitized experimental MFA validation failure causes and link callback diagnostics to initiating operation correlation IDs without changing public error classifiers.
- Use `MSALNativeAuthMFAManager.shared` instead of public construction.
- Move experimental MFA endpoint resolution and routing-cache ownership from the manager to protocol-specific SAS clients, preserving captured operation destinations.
* Add experimental MFA remote-first deletion orchestration with unchanged token-provider errors, session invalidation, and local-cleanup-only retries after confirmed remote deletion. Clear global activated/previous tokens only after the last registration is removed, retaining the current in-memory observation. Concrete Graph, networking and storage dependencies remain fail-closed placeholders.
* Block experimental MFA deletion while a target decision reservation remains in flight, even when re-enrollment invalidates or reissues its session. Deletion-token cleanup and sample deletion cannot dismiss unacknowledged incorrect-number feedback.
* Add experimental MFA approval and denial with session identity/expiry validation, number-format validation, independent in-flight reservations, and a five-entry memory-only completion cache. Re-enrollment cannot release pending reservations or let an old response retire a replacement session. Confirmed wrong numbers return `.denied`; service-reported closed sessions retire locally while uncertain failures preserve explicit retries. Acknowledged outcomes win over task cancellation. The sample waits for acknowledgment of incorrect-number feedback before showing another prompt. Concrete network/storage dependencies remain fail-closed placeholders.
* Add experimental MFA pending-session discovery and authentication-push orchestration with enhanced-push projection/fallback, identity and expiration checks, best-effort metadata refresh, and grouped polling that stops after the first positive discovery. Duplicate pushes for an active session return `[]`; polling still queries SAS and returns the original session on a match. Project protocol-specific polling token inputs before grouping while preserving the original account for challenge binding; challenge retrieval uses the current APNs observation or global activated fallback.
* Add experimental MFA authentication-method enrollment with flow-local activation and validation, a one-second grace for already-accepted validation, service confirmation before persistence, and fresh enrollment after failure or restart. Use the current APNs observation or global activated fallback; confirmed enrollment seeds missing global token history only when no stored account still has an empty token, preserving V2 validation on retry.
* Add experimental MFA APNs registration and sequential V2 token updates with captured callback routing, in-memory attempts, cancellation-aware validation waits, and sanitized callback failures. Retain confirmed account updates in memory with best-effort persistence; advance global activated/previous token history before reporting account failures unless an initially empty account token remains unconfirmed after V2 failure. New observations do not change the active batch target or queue another update.
* Add the experimental MFA manager foundation and local registration reads with cached storage snapshots, sanitized errors and cancellation propagation; use `MSALNativeAuthMFAManager.shared` instead of public construction.
* Align Native Auth receipt validation with IdentityCore's single ID-token representation; reject malformed supplied tokens before normalization and preserve validation before cache replacement.
* Validate Native Auth responses against the original request targets before replacing cached accounts; expose terminal validation failures without retry or browser fallback.
* Preserve cleared property-only claims and capability-merged additional info through the updated IdentityCore dependency. Receipt mismatches fail closed without automatic reacquisition; recovery guidance remains an SDK-owner release gate.
* Report ID-token age-assurance receipt failures as MSALInternalErrorAgeAssuranceTargetMismatch, using the accompanying IdentityCore validation update. With no requested ID-token targets, accept only an absent/empty receipt or one +all/-all entry (case-insensitive); operations without an ID token remain valid. Explicit targets require an exact identity set.
* Add an experimental MFA sample app with camera/manual enrollment UI, APNs handling, challenge presentation and a browser-based token provider. The MFA SDK remains an API stub.
* Add defaulted caller isolation to experimental `handlePushNotification` so actor-isolated callers can pass raw Apple payloads safely. Existing calls are unchanged; requires a Swift 6 compiler (Xcode 16+).
* Preserve Native Auth claims across asynchronous entry points and flow continuations, and expose underlying SDK errors.
* Bundle matching dSYMs in SwiftPM integration-test XCFrameworks and validate per-architecture UUIDs before packaging #3211

## [2.19.2]
* Fix Native Auth V2 to preserve server-returned tenant paths, continuation URLs, and query parameters after the initial authorize-challenge, without injecting the configured test slice into server links. Log authority and test-slice mismatches.

## [2.19.1]
* Update IdentityCore to fix a OneAuth duplicate-symbol collision.

## [2.19.0]
* Add request-scoped nested authentication parameters (`nestedAuthBrokerClientId` and `nestedAuthBrokerRedirectUri`) on `MSALTokenParameters`, gated behind the `enable_request_scoped_nested_auth` flight (default OFF).
* Expose and preserve additionalProperties in individual claim requests; requires the accompanying IdentityCore submodule update.

## [2.18.1]
* Wait for the app to call `signIn()` before acquiring tokens after Native Auth V2 password-reset MFA verification, consistent with normal reset and strong-auth registration completion.
* Expose Native Auth V2 non-password attribute validation failures through `MSALNativeAuthFlowError.isInvalidAttributes`, with affected attribute names in `errorDescription`.
* Remove the unused experimental Native Auth V2 `MSALNativeAuthAttributesInvalidState` and `MSALNativeAuthAttributesInvalidDelegate`.
* Fix Native Auth V2 authorize-challenge handling of `InsufficientAuthorization` responses carrying a continuation token and the requested flow entry link.
* Remove `password` from `MSALNativeAuthSignInParametersV2`.
* Remove `isInvalidCredentials` from `MSALNativeAuthFlowError`; incorrect passwords are reported through `isInvalidPassword`.
* Add resendChallenge for MFAVerificationRequiredState and StrongAuthVerificationRequiredState
* Require authentication-method selection when Native Auth V2 sign-up discovers an existing account with multiple email/password methods.
* Remove `password` from the `MSALNativeAuthSignUpParametersV2` API.
* Send username on signUpStart for Native Auth V2
* Scopes and Claims are now sent at the start of the Native Auth v2 flows
* Add SMS and email just-in-time authentication method enrollment to Native Auth V2, preserving sign-in, sign-up, and password-reset continuations.
* Update Native Auth V2 error handling to match the API contract

## [2.17.1]
* Update IdentityCore to 2.17.1 to use tenant-scoped SFRT flights in Broker builds while preserving the shared flight provider for non-Broker clients.

## [2.17.0]
* Skip unsupported Native Auth V2 authentication methods with warning logs while preserving supported choices in the server-provided order.
* Require explicit app selection when Native Auth V2 sign-in offers multiple supported primary authentication methods. After selecting password, apps must supply it through the password-required callback; upfront passwords are not retained across selection.

## [2.16.0]
* Add Native Auth V2 SSPR SMS authentication method selection support.
* Add Native Auth V2 email OTP + email password sign-up #3093
* Add Native Auth V2 email OTP sign-in #3085
* Add SignIn v2 #3079

## [2.15.0]
* Add SSPR V2 #3039
* Add `MSALExternalKeyPair` and an additive AT PoP authentication-scheme initializer for caller-owned RSA keys.
* Update IdentityCore with external RSA key validation and injected PoP manager support.

## [2.14.1]
* Hotfix release for redirect looping and telemetry missing for browser handoff

## [2.14.0]
* Update IdentityCore submodule to 1.26.0 to pull in CommonCore telemetry, macOS XPC reliability, and security hardening (common core #1897 telemetry, #1886 device-token, #1889 CBA, canPerform, xpc-errors, watchdog, flight-race, string-hardening, reqCnf, UX-callbacks, PRT, cloud-host)

## [2.13.1]
* Update IdentityCore submodule to Gate the reqCnf presence validation for Pop token true by default and properly read token type on Extension and Dom API (#1891)

## [2.13.0]
* Update IdentityCore submodule to pull in DI foundation (common core #1810 WPJ, #1838 hardening, #1809 throttling)
* Migrating MSAL automation pipeline to ACES shared pool.
* Update minimum supported version to iOS 17.0 and macOS 14.0 #2918

## [2.12.1]
* Fix visionOS build failure: add visionos(2.0) availability annotation
* Remove sessionCorrelationId persistence code not required

## [2.12.0]
* Add SECURITY.md with Microsoft standard security policy #2976
* Add Delos and GovSG sovereign cloud environments in `MSALAADAuthority`. (#2984)
* Adding Get Device Token API for shared device mode #2980
* Improve UI tests performance #2981
* Close cookies popup in automation tests #2985
* Fix CocoaPods validation by adding missing IdentityCore imports for Get Device Token API #2994

## [2.11.0]:
* Rename file on disk to match Xcode #2909
* Provide public api to set custom headers for CIAM requests #2862

## [2.10.0]:
* Add changes in podspec to support swift files added in common-core #2846
* Add a property in MSAL global config allowing 1st party apps to opt into using bound app refresh tokens #2896
* Add error handling for MSALErrorServerInvalidRequestResetPasswordRequired, error code mapping for STS error 50142 (SecureChangePasswordDueToConditionalAccess) #2867
* Add French cloud environment in MSALAADAuthority #2898
* Fix a bug when registering MFA in webview #2908

## [2.9.0]:
* Return RT in CIAM public api #2854
## [2.8.2]
* Support POP and claims in browser core

## [2.8.1]
* Update target device/OS when generating documentation.

## [2.8.0]
* Native auth: use slice config when refreshing access token #2813
* Modify podspec to set macro for importing Swift bridging header in common-core

## [2.7.0]
* Use autolayout for loading indicator #2787
  
## [2.6.0]
* Support domain_hint param #2759

## [2.5.2]
* Update changes from version 2.4.3

## [2.5.1]
* Allow duna external idp on MacOs

## [2.5.0]
* Awaiting MFA Delegate now automatically returns the AuthMethods to be used when calling MFA Challenge #2687
* SDK now handles SMS as strong authentication method #2722

## [2.4.3]
* Fix issue with legacy keychain on macOS.

## [2.4.2]
* Bug fix to prevent crash when deallocating STK SecKeyRef

## [2.4.1]
* Allow cookies in duna resume request (#2732)

## [2.4.0]
* Prevent double conversion of MSALInternal error #2688

## [2.3.0]
* Fix automation tests (#2673)

## [2.2.0]
* Make native auth MFA feature more backward compatible (#2645)

## [2.1.0]
* Integrate Broker XPC service into Mac Sample app
* Update minimum supported version to iOS 16.0 and macOS 11.0 (#2623)
* Handle account removed suberror in brokers and MSALs (#2630)

## [2.0.0]
* Use a single family refresh token (#2550)
* Removed deprecated APIs, including legacy initializers, account management methods and token acquisition methods, and the MSALTelemetry interface (#2577)
* Enforced requirement for a valid ParentViewController (with a window) in interactive token requests (#2590)
* Removed deprecated methods from native auth public interface (#2588)
* Removed the deprecated MSALLogger interface and implementation class (#2591)
* Enforced a valid broker-capable redirect URI format for AAD scenarios (#2592)
* Merged the MSALAccount (MultiTenantAccount) category into the MSALAccount protocol and removed the MSALAccount+MultiTenantAccount.h (#2594)
* Added [MSAL 2.x Migration Guide](docs/MSAL_2x_Migration_Guide.md) to assist developers in upgrading from MSAL 1.x to 2.x. (#2614)

## [1.9.0]
* Add feature flags provider to be controlled from broker (#2540)
* Added GitHub issue templates for better issue tracking and reporting (#2554)

## [1.8.1]
* Cherry pick DUNA "resume" action fix #2558

## [1.8.0]
* Support sendable result (#2518)
* Support DUNA protocol for CBA flow (#2508)

## [1.7.0]
* Add support for claims request in native authentication signIn (#2496)
* Move native auth public methods to parameter class (#2492)

## [1.6.3]
* Merge 1.6.1-hotfix

## [1.6.2]:
* Add native auth instructions to error description when reset password required is returned (#2582)
* Save error received from ESTS, and return it to the client on silent broker calls (#2379)
* Support web_page_uri (#2384)

## [1.6.1-hotfix]
* Add support of "lookup" mode in broker #2414

## [1.6.1]:
* Support extra query parameters on logout endpoint (#2339)
* Add support functions to help broker improve cross cloud experience (#2361)

## [1.6.0]:
* Support extra query parameters on logout endpoint (#2339)

## [1.5.1]:
* Parse and add STS error codes in token error result (#2319)
* VisionOS support added (#2139)

## [1.5.0]
* Increased macOS minimum version to 10.15 (#2220)
* Added Native Auth feature for MacOS to interact with the Microsoft Entra ID services (#2220)

## [1.4.2]
* Fix invalid cert auth request handling (hotfix). (#2278)

## [1.4.1]
* Update Native Auth logging levels for improved clarity and consistency. (#2184)
* Update common core submodule with changes related to upgrade registration. (#2180)
* Add a new flag MSALThrottlingCacheHitKey for error returned from client's throttling. (#2257)
* Update common core submodule with device register action with token protection hint. (#2244)
* Native Auth logs are appropriately masked to ensure sensitive information is protected. (#2253)

## [1.4.0]:
* Add platform sequence param. #2192
* Native auth can now store multiple access tokens related to different resources.

## [1.3.3]
* Update common core submodule.
* Automation improvements.

## [1.3.2]
* Add forceRefresh param to ignore AT in cache and request a new AT.

## [1.3.1]
* Preferred auth method added to device information, returned from broker

## [1.3.0]
* Added Native Auth feature to interact with the Microsoft Entra ID services

## [1.2.24]
* Fix pkey auth after server side removal of registration to use isDeviceRegistered flag from ssoContext.

## [1.2.23]
* Fix pkey auth after server side removal of registration

## [1.2.22]
* Add privacy manifest (#1984)

## [1.2.21]
* Add additional error codes for PSSO KeyId mismatch (#1946)

## [1.2.20]
* Updated common core submodule with changes for platform sso and mapping broker version in token result 

## [1.2.19]
* Introduce a way to inject external WKWebviewConfiguration for MSIDWebviewUIController - needed for MSAL C++ (#1308)

## [1.2.18]
* Fix duplicate values for error JIT codes (#1893)

## [1.2.17]
* Added ccs request id header (#1844)
* Report WPJ v2 telemetry capability. (common core #1297)
* Add separate error code for OneAuth telemetry purpose (common core #1292)
* Logging improvements (common core #1290)
* Rename some internal macro (common core #1300)

## [1.2.16]
* Expose APIs for manually setting time_Interval for request and session resource (#1288)

## [1.2.15]
* Moving master branch history to main (#1787)

## [1.2.14]
* Added method name with line number for errors in telemetry (#1795)

## [1.2.13]
* Remove references to deprecated APIs. (#1779)

## [1.2.12]
* Support read device info when ecc is on. (#1714)
* Add troubleshooting flow when doing Just in Time registration (#1646)

## [1.2.11]
* Updated extraDeviceInfo to include platform sso status on macOS
* Created CIAM authority for MSAL (#1682)
* Add support PKeyAuthPlus and ECC based JWT signature generation. Common Core PR : (#1044)

## [1.2.10]
* Performed testing for CIAM behaviors in MSAL (#1668)

## [1.2.9]
* Add more detailed error codes for JIT (#1639)
* Add support for nested auth protocol (#1631)

## [1.2.8]
* Fix a crash when identity is nil during getting device registration information on iOS (#1184)

## [1.2.7]
* Fix logger statement (#1630)
* Address github issue 1141 when getting current account crashes by using await in Swift (#1634)

## [1.2.6]
* Update minimum OS version to iOS14 and macOS 10.13

## [1.2.5]
* Expose additional device information by tenantId

## [1.2.4]
* Expose extra deviceInfo
* Ignore sign in status on account removal from ODSP cache #1541

## [1.2.3]
* Stop extra background tasks in the system webview case.
* Minor fixes.

## [1.2.2]
* Minor fixes & CI changes.

## [1.2.1]
* Fixed zipping in release pipeline to preserve symlinks in xcframework

## [1.2.0]
* Multi-tenant PkeyAuth support in MSAL (#1438)
* Add support to wipe cache for all accounts (#1426)

## [1.1.26]
* Added more string utils in common core (#1417)
* Fixed links in iframe to open in themselves instead of browser for embedded web views (#1424)

## [1.1.25]
* Added public API to pass EQP to the /token endpoint (#1406) 
* Return device join status regardless of SSO extension error(#1403)

## [1.1.24]
* Use base64URLEncoding for RSA modules (#1399)

## [1.1.23]
* Add helper for cross cloud B2B support in broker (#1370)
* Add support of "create" prompt (#1384)
* Fixed bug where background task was prematurely ended. (#1388)

## [1.1.22]
* Added more logging within common core throttling logic
* Updated release pipeline to publish public docs as last step (#1366)

## [1.1.21] - 2021-08-20
* Update release pipeline to publish public docs (#1359)

## [1.1.20] - 2021-07-19
* Migrated PR validation pipeline from Travis to Azure DevOps.(#1333)

## [1.1.19] - 2021-06-14: 
* Changed some of the logging levels from info to verbose per customer request
* Minimum Xcode version bumped to 12.2
* Add CCS hint header (#1300)

## [1.1.18] - 2021-05-17: 
* Minimum Xcode version bumped to 12.2
* Add CCS hint header (#1300)
* Update 'ts' field in AT Pop payload from string to number (#1310)

## [1.1.17] - 2021-04-19
* Added telemetry for different token refresh timing

## [1.1.16] - 2021-03-19
* Support empty or nil access token in MSAL token response (#1256)
* Implement throttling. 

## [1.1.15] - 2021-02-19
* Mask EUII in logs (#1206)
* Fixes to ADO release pipeline. (#1236)
* Fixed required attributes in SHR of AT Pop. (#1267)

## [1.1.14] - 2021-01-19
* Removed identity core classes from public api (#1158).
* Fixed possible deadlock caused by thread explosion (#1175)
* Added pipeline configuration to generate framework for SPM & automate MSAL release (#1194)
* Extend iOS background tasks to silent and interactive requests
* Change order of FRT/MRRT lookup for silent token refreshes

## [1.1.13] - 2020-12-04
* Adding nil check before assigning error when developers try to get account by username from MSALPublicClientApplication, this will help to prevent a crash when passing in nil as error ponter from the API

## [1.1.12] - 2020-12-02
* Added cross-cloud B2B support.
* Fixed logic to handle links that open in new tab for embedded webview.
* AccountForUsername from MSALPublicClientApplication will return nil back when username is nil or empty, error will be provided if a valid error pointer is passed in via this API
* Updated user guide to provide a sample Swift & ObjC code for querying a specific account and return token silently when multiple accounts are present in the cache. 
* Added client-side fix for the known ADFS PKeyAuth issue. (#1150)

## [1.1.11] - 2020-10-16
* Enabled PKeyAuth via UserAgent String on MacOS 
* Added a public API for both iOS and MacOS that returns a default recommended WKWebview
configuration settings. This API can be found in MSALWebviewParameters.h, along with an
example of usage. 
* Updated MSAL iOS/MacOS test apps to use aforementioned API to generate a default WKWebview object with recommended default settings for the PassedIn mode.
* Add public interface for asymmetric key/factory for cpp djinni interface
* Update RSA signing code and add conditional check for supported iOS/osx platforms.
* Update repo pipelines running on Xcode 12
* Return private key attributes on key pair generation.
* Bring in latest from dev branch for iOS 14 build


## [1.1.10] - 2020-09-21
* Fixed account filtering logic by accountId or username where accounts are queried from multiple sources.
* Fixed isSSOAccount flag on the MSALAccount when MSAL reads accounts from multiple sources.

## [1.1.9] - 2020-09-16
* Ignore duplicate certificate authentication challenge in system webview.
* Make webview parameters optional in MSALSignoutParameters #1086
* Support wiping external account #1085
* Normalize account ID for cache lookups (#1084)
* Add documentation for Proof-of-Possession for Access tokens.
* Support forgetting cached account (#1077)
* Add SSO Seeding call in MSAL Test MacApp 
* Fix custom webview bug in MSAL Test MacApp
* Update MSIDBaseBrokerOperationRequest in common-core
* Fix grammar in comments.
* Support bypassing redirect uri validation on macOS (#1076)
* Indicate whether SSO extension account is available for device wide SSO (#1065)
* Add swift static lib target to common core to support AES GCM.
* Enabled XCODE 11.4 recommended settings by default per customer request.
* Append 'PkeyAuth/1.0' keyword to the User Agent String to reliably advertise PkeyAuth capability to ADFS.
* Add a flag to disable logger queue.

## [1.1.8] - 2020-08-24
* Disabling check for validating result Account.
* Fix unused parameter errors and add macOS specific test mocks.
* Move openBroswerResponse code into its operation (#1020)
* Include redirect uri in body when redeeming refresh token at token endpoint (#1020)
* Expose MSAL SDK Version in public client (#1051)
* Cleanup noisy SSO extension logs (#1047)
* Mark RSA public key as extractable (#1049)
* Cleanup main product targets from test files (#1046)
* Replaced launch image by launch controller and update test app icon with correct size  (#1048)
* Modify MSALRedirectUri and MSALRedirectUriVerifier to use existing methods from common core  (#1045)
* Save PRT expiry interval in cache to calculate PRT refresh interval more reliably (#1019)
* update new variable in configuration to allow user by pass URI check (#1013)
* Refactor crypto code for cpp integration and add api to generate ephemeral asymmetric key pair (#1018)
* update MSAL test app for SSO Seeding flow #1021
* update new variable in configuration to allow user by pass URI check #1013
* Refactor crypto code for cpp integration and add api to generate ephemeral asymmetric key pair. #1018
* Update logger from Identity Core. (#1009)

## [1.1.9] - 2020-08-20
### Added
* Enabled the following XCODE 11.4 recommended settings by default per customer request
 -CLANG_ANALYZER_LOCALIZABILITY_NONLOCALIZED = YES;
 -CLANG_WARN_DEPRECATED_OBJC_IMPLEMENTATIONS = YES;
 -CLANG_WARN_OBJC_IMPLICIT_RETAIN_SELF = YES;
 -Renamed private properties within "MSIDLastRequestTelemetry.m" to address nested dispatch call issues that arise by enabling above implicit retain self setting.
 * Updated supported platforms in readme

## [1.1.7] - 2020-07-31
### Added
* New variable in configuration to allow user bypass redirect URI check (#1013)
* New API to check if compatible AAD broker is available (#1011) 

## [1.1.6] - 2020-07-24

### Added    
* Support proof of possession for access tokens (#926)    

### Fixed    
* Clean up account metadata on account removal (#999)    
* Silent token lookup for guest accounts with different UPNs (#986)        

## [1.1.5] - 2020-06-19
 
### Added
* Switch to PkeyAuth on macOS (common library #734)
* Support returning additional WPJ info (#931)

### Fixed
* Fixed PkeyAuth when ADFS challenge is URL encoded (common library #750)
* Fixed CBA handling in MSAL (common library #751)
* Fixed failing unit tests on 10.15 (#760)
* Include correlationID in error response (#908)


## [1.1.4] - 2020-06-05

### Fixed
* Fix handling of certificate based authentication challenge.

## [1.1.3] - 2020-05-22

### Added
* Support client side telemetry in ESTS requests (#930)

### Fixed
* Add logging for enrollment id mismatch for access tokens (#932)
* Protect legacy macOS cache when MSAL writes into ADAL cache (common core #729)
* Fix NTLM crash when window is not key (common core #724)
* Fixed authority validation for developer known authorities (#913)
* Pass prompt=login for signed out accounts (#919)
* Don't require URL scheme registration in Info.plist for app extensions (#914)

## [1.1.2] - 2020-04-17

### Added
* Support SSO in Safari in AAD SSO extension
* Additional automation tests for AAD national cloud scenarios 
* Convert access denied error to cancelled on MSAL side (#894)
* Resolved conflict between initWithParentController API on App Store upload (#893)

## [1.1.1] - 2020-03-27

### Fixed
* Fixed macOS cache on 10.15 when App Identifier Prefix is different from TeamId
* Remove SHA-1 dependency from production library
* Fixed SSO extension + MSIT MFA
* Fixed SSO extension swipe down cancellation case
* Handle http headers coming from iOS broker when it is either a NSDictionary or NSString
* Updated readme to include information about Microsoft Enterprise SSO plug-in for Apple devices and shared device scenarios (#881)

## [1.1.0] - 2020-03-20

### Added
- iOS 13 SSO Extension support
- Support ASWebAuthenticationSession on macOS 10.15
- Track account sign-in and sign-out state
- Support signOut from device if device is configured as shared through MDM

## [1.0.7] - 2020-01-29
### Fixed
- Keyed unarchiver deserialization fix for iOS 11.2
- [Broker patch] Fixed account lookups and validation with the same email (#827)

## [1.0.6] - 2020-01-03
### Fixed
- Set mobile content type for the WKWebView configuration (#810)
- Better error handling for missing broker query schemes (#811)
- Enable dogfood Authenticator support by default (#812)
- Optimiza external account writing logic (#813)

## [1.0.5] - 2019-12-13
### Fixed
- Account lookup fix when no refresh tokens present (#799)

## [1.0.4] - 2019-11-26
### Fixed
- Fixed external account matching when identifier is not present (#787)

## [1.0.3] - 2019-11-15
### Added
- Added default implementation for ADAL legacy persistence

### Fixed
- Fixed error logging when MSAL was logging false positives

## [1.0.2] - 2019-10-29
### Fixed
- Make trustedApps in MSALCacheConfig writable to allow apps sharing keychain on macOS
- Always write to the data protection keychain on macOS 10.15

## [1.0.1] - 2019-10-25
### Added
- Support for apps that are present in multiple clouds
- Better logging when error is created

### Fixed
- Block swipe to dismiss for auth controller
- Remove arm64e architecture
- Pass custom keychain group for broker requests

## [1.0.0-hotfix2] - 2020-01-27
### Fixed
- [Broker patch] Keyed unarchiver deserialization fix for iOS 11.2

## [1.0.0-hotfix1] - 2020-01-21
### Fixed
- [Broker patch] Fixed account lookups and validation with the same email (#827)

## [1.0.0] - 2019-09-26
### Fixed
- Return type of the account claims

### Updated
- MSAL version number and availability. MSAL for iOS and macOS is now generally available. 

## [0.8.0] - 2019-09-20
### Updated
- Improved Readme.md
- Added library reference
- Improved threading behavior around main thread checks

## [0.7.1] - 2019-09-11
### Added
- Update ACL authorization tag to kSecACLAuthorizationDecrypt for adding trusted applications to keychain items on OSX.

## [0.7.0] - 2019-09-09
### Added
- iOS 13 support for ASWebAuthenticationSession
- Support keychain access groups on macOS 10.15

## [0.6.0] - 2019-08-22
### Added 
- Enable iOS 13 compatible broker
- Implement ACL control for macOS keychain

## [0.5.0] - 2019-07-30
### Updated
- Added initial macOS support
- Better resolution of authorities for silent token acquisition
- Added backward compatibility for legacy account storages
- Added backward compatibility for ADAL macOS cache

## [0.4.3] - 2019-05-24
### Updated
- Updated to newer v2 broker protocol version

## [0.4.2] - 2019-05-06
### Fixed
- Applying 0.3.1 hotfix changes to latest 0.4.x release

## [0.4.1] - 2019-05-02
### Fixed
- Removed linked frameworks from static library targets

## [0.4.0] - 2019-04-25
### Added
- Updated MSAL Public API surface to be more extensible and intuitive
- Added support for custom B2C domains
- Improved MSAL error handling

## [0.3.4] - 2019-03-07
### Fixed
- Improve logging for token removal scenarios
- Use ASCII for PKCE code challenge
- Don't return Access token if ID token/Account are missing

## [0.3.3] - 2019-05-29
### Updated
- Ignore cached fields in JSON if they contains "null"

## [0.3.2] - 2019-05-24
### Updated
- Updated to newer v2 broker protocol version

## [0.3.1] - 2019-05-06
### Fixed
- Better error handling in CBA cancellation flows
- Don't read corrupted refresh tokens from cache

## [0.3.0] - 2019-04-22
### Added
- Added broker support to MSAL iOS SDK

## [0.2.3] - 2019-02-12
### Fixed
- Fix issue when authorization code cannot be read due to a dummy fragment in response URL for B2C (#456)

## [0.2.2] - 2018-11-05
### Fixed
- Fix warnings in the keychain component

## [0.2.1] - 2018-10-29
### Added
- Fix clang analyzer issues.
- WKWebView drops network connection if device got locked on iOS 12. It is by design and not configurable.
- Improved schema compatibility with other MSAL/ADAL SDKs
- Optimize silent requests

## [0.2.0] - 2018-09-18
### Added
- Support for different authority aliases 
- Support for sovereign clouds
- Support for claims challenge
- Better resiliency in case of server outages

## [0.1.4] - 2018-09-12
### Added
- Cache coexistence with older ADAL versions
- Support for SFAuthenticationSession
- Support for WKWebView

## [0.1.3] - 2018-04-23
### Added
- CocoaPods podspec

## [0.1.2] - 2018-01-30
### Added
- GDPR compliance mechanism for MSAL logs and telemetry through PII enabled/disabled flags
- Sample app in Swift

### Corrected
- Nullability identifiers in some classes 

## [0.1.1] - 2017-05-10
### Changed
- MSAL for ObjC no longer targets test slice by default (#195)

## [0.1.0] - 2017-05-08
### Added
- Initial BUILD Preview Release of MSAL for ObjC!
- The initial MSAL for ObjC preview only support iOS 9 and later. macOS support will later.
- Support for native client token acquisition using `MSALPublicClientApplication`
- Interactive auth support using `SFSafariViewController`
- iOS Keychain token caching
- Logging via registered callback in `MSALLogger`
- Telemetry events via registered callback in `MSALTelemetry`
