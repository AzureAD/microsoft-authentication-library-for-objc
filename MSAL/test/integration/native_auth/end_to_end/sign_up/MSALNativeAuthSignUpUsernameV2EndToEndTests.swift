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

import Foundation
import XCTest
import MSAL

final class MSALNativeAuthSignUpUsernameV2EndToEndTests: MSALNativeAuthEndToEndBaseTestCase {

    // Hero Scenario 2.1.1. Sign up – with Email Verification (Email & Email OTP)
    @MainActor
    func test_signUpWithCode_withEmailVerification_succeeds() async throws {
        guard let sut = initialisePublicClientApplication(
            clientIdType: .code,
            customAuthorityURLFormat: .tenantSubdomainTenantId
        ) else {
            XCTFail("Missing information")
            return
        }

        let password = generateRandomPassword()
        let usernameOTP = await createEmailProviderAccount(password: password)
        guard !usernameOTP.isEmpty else {
            return
        }

        let codeRequiredExp = expectation(description: "code required")
        let delegate = SignUpV2DelegateSpy(expectation: codeRequiredExp)
        let parameters = MSALNativeAuthSignUpParametersV2(username: usernameOTP)
        parameters.correlationId = correlationId

        markEmailCheckpoint()
        sut.signUpV2(parameters: parameters, delegate: delegate)

        await fulfillment(of: [codeRequiredExp])
        try skipIfEmailOTPThrottled(delegate.error)

        guard delegate.onCodeRequiredCalled,
              let codeRequiredState = delegate.codeRequiredState
        else {
            XCTFail("OTP not sent")
            return
        }
        checkCodeRequired(delegate)

        guard let code = await retrieveCodeFor(email: usernameOTP, password: password) else {
            XCTFail("OTP code not retrieved from email")
            return
        }

        let signInAfterSignUpRequiredExp = expectation(description: "sign in after sign up required")
        delegate.reset(expectation: signInAfterSignUpRequiredExp)
        codeRequiredState.submitCode(code, delegate: delegate)

        await fulfillment(of: [signInAfterSignUpRequiredExp])

        guard delegate.onSignInAfterSignUpRequiredCalled,
              let signInAfterSignUpState = delegate.signInAfterSignUpState
        else {
            XCTFail("onSignInAfterSignUpRequired not called")
            return
        }

        try await continueSignInAfterSignUp(
            state: signInAfterSignUpState,
            delegate: delegate,
            username: usernameOTP
        )
    }

    // Hero Scenario 2.1.2. Sign up – with Email Verification as LAST step & Custom Attributes (Email & Email OTP)
    @MainActor
    func test_signUpWithCode_withEmailVerificationAsLastStepAndCustomAttributes_succeeds() async throws {
        guard let sut = initialisePublicClientApplication(
            clientIdType: .codeAndAttributes,
            customAuthorityURLFormat: .tenantSubdomainTenantId
        ) else {
            XCTFail("Missing information")
            return
        }

        let password = generateRandomPassword()
        let usernameOTP = await createEmailProviderAccount(password: password)
        guard !usernameOTP.isEmpty else {
            return
        }

        let codeRequiredExp = expectation(description: "code required")
        let delegate = SignUpV2DelegateSpy(expectation: codeRequiredExp)
        let parameters = MSALNativeAuthSignUpParametersV2(username: usernameOTP)
        parameters.attributes = AttributesStub.allAttributes
        parameters.correlationId = correlationId

        markEmailCheckpoint()
        sut.signUpV2(parameters: parameters, delegate: delegate)

        await fulfillment(of: [codeRequiredExp])
        try skipIfEmailOTPThrottled(delegate.error)

        guard delegate.onCodeRequiredCalled,
              let codeRequiredState = delegate.codeRequiredState
        else {
            XCTFail("OTP not sent")
            return
        }
        checkCodeRequired(delegate)

        guard let code = await retrieveCodeFor(email: usernameOTP, password: password) else {
            XCTFail("OTP code not retrieved from email")
            return
        }

        let signInAfterSignUpRequiredExp = expectation(description: "sign in after sign up required")
        delegate.reset(expectation: signInAfterSignUpRequiredExp)
        codeRequiredState.submitCode(code, delegate: delegate)

        await fulfillment(of: [signInAfterSignUpRequiredExp])

        guard delegate.onSignInAfterSignUpRequiredCalled,
              let signInAfterSignUpState = delegate.signInAfterSignUpState
        else {
            XCTFail("onSignInAfterSignUpRequired not called")
            return
        }

        try await continueSignInAfterSignUp(
            state: signInAfterSignUpState,
            delegate: delegate,
            username: usernameOTP
        )
    }

    // Hero Scenario 2.1.3. Sign up – with Email Verification as FIRST step & Custom Attributes (Email & Email OTP)
    @MainActor
    func test_signUpWithCode_withEmailVerificationAsFirstStepAndCustomAttributes_succeeds() async throws {
        guard let sut = initialisePublicClientApplication(
            clientIdType: .codeAndAttributes,
            customAuthorityURLFormat: .tenantSubdomainTenantId
        ) else {
            XCTFail("Missing information")
            return
        }

        let password = generateRandomPassword()
        let usernameOTP = await createEmailProviderAccount(password: password)
        guard !usernameOTP.isEmpty else {
            return
        }

        let codeRequiredExp = expectation(description: "code required")
        let delegate = SignUpV2DelegateSpy(expectation: codeRequiredExp)
        let parameters = MSALNativeAuthSignUpParametersV2(username: usernameOTP)
        parameters.correlationId = correlationId

        markEmailCheckpoint()
        sut.signUpV2(parameters: parameters, delegate: delegate)

        await fulfillment(of: [codeRequiredExp])
        try skipIfEmailOTPThrottled(delegate.error)

        guard delegate.onCodeRequiredCalled,
              let codeRequiredState = delegate.codeRequiredState
        else {
            XCTFail("OTP not sent")
            return
        }
        checkCodeRequired(delegate)

        guard let code = await retrieveCodeFor(email: usernameOTP, password: password) else {
            XCTFail("OTP code not retrieved from email")
            return
        }

        let attributesRequiredExp = expectation(description: "attributes required")
        delegate.reset(expectation: attributesRequiredExp)
        codeRequiredState.submitCode(code, delegate: delegate)

        await fulfillment(of: [attributesRequiredExp])

        guard delegate.onAttributesRequiredCalled,
              let attributesRequiredState = delegate.attributesRequiredState
        else {
            XCTFail("onAttributesRequired not called")
            return
        }
        let scenario = delegate.scenario
        XCTAssertEqual(scenario, .signUp)
        XCTAssertFalse(attributesRequiredState.attributes.isEmpty)

        let signInAfterSignUpRequiredExp = expectation(description: "sign in after sign up required")
        delegate.reset(expectation: signInAfterSignUpRequiredExp)
        attributesRequiredState.submitAttributes(AttributesStub.allAttributes, delegate: delegate)

        await fulfillment(of: [signInAfterSignUpRequiredExp])

        guard delegate.onSignInAfterSignUpRequiredCalled,
              let signInAfterSignUpState = delegate.signInAfterSignUpState
        else {
            XCTFail("onSignInAfterSignUpRequired not called")
            return
        }

        try await continueSignInAfterSignUp(
            state: signInAfterSignUpState,
            delegate: delegate,
            username: usernameOTP
        )
    }

    // Hero Scenario 2.1.4. Sign up – with Email Verification as FIRST step & Custom Attributes over MULTIPLE screens (Email & Email OTP)
    @MainActor
    func test_signUpWithCode_withEmailVerificationAsFirstStepAndCustomAttributesOverMultipleScreens_succeeds() async throws {
        guard let sut = initialisePublicClientApplication(
            clientIdType: .codeAndAttributes,
            customAuthorityURLFormat: .tenantSubdomainTenantId
        ) else {
            XCTFail("Missing information")
            return
        }

        let password = generateRandomPassword()
        let usernameOTP = await createEmailProviderAccount(password: password)
        guard !usernameOTP.isEmpty else {
            return
        }

        let codeRequiredExp = expectation(description: "code required")
        let delegate = SignUpV2DelegateSpy(expectation: codeRequiredExp)
        let parameters = MSALNativeAuthSignUpParametersV2(username: usernameOTP)
        parameters.correlationId = correlationId

        markEmailCheckpoint()
        sut.signUpV2(parameters: parameters, delegate: delegate)

        await fulfillment(of: [codeRequiredExp])
        try skipIfEmailOTPThrottled(delegate.error)

        guard delegate.onCodeRequiredCalled,
              let codeRequiredState = delegate.codeRequiredState
        else {
            XCTFail("OTP not sent")
            return
        }
        checkCodeRequired(delegate)

        guard let code = await retrieveCodeFor(email: usernameOTP, password: password) else {
            XCTFail("OTP code not retrieved from email")
            return
        }

        let firstAttributesExp = expectation(description: "first attributes step")
        delegate.reset(expectation: firstAttributesExp)
        codeRequiredState.submitCode(code, delegate: delegate)

        await fulfillment(of: [firstAttributesExp])

        guard delegate.onAttributesRequiredCalled,
              let firstAttributesState = delegate.attributesRequiredState
        else {
            XCTFail("onAttributesRequired not called")
            return
        }

        let secondAttributesExp = expectation(description: "second attributes step")
        delegate.reset(expectation: secondAttributesExp)
        firstAttributesState.submitAttributes(AttributesStub.attribute1, delegate: delegate)

        await fulfillment(of: [secondAttributesExp])

        guard delegate.onAttributesRequiredCalled,
              let secondAttributesState = delegate.attributesRequiredState
        else {
            XCTFail("onAttributesRequired not called")
            return
        }

        let finalSubmitExp = expectation(description: "final attributes submission")
        delegate.reset(expectation: finalSubmitExp)
        secondAttributesState.submitAttributes(AttributesStub.attribute2, delegate: delegate)

        await fulfillment(of: [finalSubmitExp])

        guard delegate.onSignInAfterSignUpRequiredCalled,
              let signInAfterSignUpState = delegate.signInAfterSignUpState
        else {
            XCTFail("onSignInAfterSignUpRequired not called")
            return
        }

        try await continueSignInAfterSignUp(
            state: signInAfterSignUpState,
            delegate: delegate,
            username: usernameOTP
        )
    }

    // use case 2.1.5. Sign up - with Email & OTP resend email OTP
    @MainActor
    func test_signUpWithEmailOTP_resendEmail_success() async throws {
        guard let sut = initialisePublicClientApplication(
            clientIdType: .code,
            customAuthorityURLFormat: .tenantSubdomainTenantId
        ) else {
            XCTFail("Missing information")
            return
        }

        let password = generateRandomPassword()
        let username = await createEmailProviderAccount(password: password)
        guard !username.isEmpty else {
            return
        }

        let codeRequiredExp = expectation(description: "code required")
        let delegate = SignUpV2DelegateSpy(expectation: codeRequiredExp)
        let parameters = MSALNativeAuthSignUpParametersV2(username: username)
        parameters.correlationId = correlationId

        markEmailCheckpoint()
        sut.signUpV2(parameters: parameters, delegate: delegate)

        await fulfillment(of: [codeRequiredExp])
        try skipIfEmailOTPThrottled(delegate.error)

        guard delegate.onCodeRequiredCalled,
              let codeRequiredState = delegate.codeRequiredState
        else {
            XCTFail("OTP not sent")
            return
        }
        checkCodeRequired(delegate)

        guard let code1 = await retrieveCodeFor(email: username, password: password) else {
            XCTFail("OTP code could not be retrieved")
            return
        }

        let resendCodeRequiredExp = expectation(description: "code required again")
        delegate.reset(expectation: resendCodeRequiredExp)

        markEmailCheckpoint()
        codeRequiredState.resendCode(delegate: delegate)

        await fulfillment(of: [resendCodeRequiredExp])
        try skipIfEmailOTPThrottled(delegate.error)

        guard delegate.onCodeRequiredCalled else {
            XCTFail("Resend code method should have been called")
            return
        }

        guard let code2 = await retrieveCodeFor(email: username, password: password) else {
            XCTFail("OTP code could not be retrieved")
            return
        }

        XCTAssertNotEqual(code1, code2, "Resent code should be different from the original code")
    }

    // use case 2.1.6. Sign Up - with Email & OTP, User already exists with given email as email-otp account
    @MainActor
    func test_signUpWithEmailOTP_andExistingAccount() async throws {
        guard let sut = initialisePublicClientApplication(
            clientIdType: .code,
            customAuthorityURLFormat: .tenantSubdomainTenantId
        ), let username = retrieveUsernameForSignInCode() else {
            XCTFail("Missing information")
            return
        }

        let existingCodeExp = expectation(description: "existing account code required")
        let delegate = SignUpV2DelegateSpy(expectation: existingCodeExp)
        let parameters = MSALNativeAuthSignUpParametersV2(username: username)
        parameters.correlationId = correlationId

        sut.signUpV2(parameters: parameters, delegate: delegate)

        await fulfillment(of: [existingCodeExp])
        try skipIfEmailOTPThrottled(delegate.error)

        let state = try XCTUnwrap(delegate.existingAccountCodeRequiredState)
        XCTAssertTrue(state.channel.isEmailType)
        XCTAssertGreaterThan(state.codeLength, 0)
        XCTAssertEqual(delegate.scenario, .signIn)
        XCTAssertFalse(delegate.onCodeRequiredCalled)
        XCTAssertFalse(delegate.onFlowCompletedCalled)
        XCTAssertFalse(delegate.onFlowErrorCalled)
    }

    @MainActor
    func test_signUpWithNewEmailAndExistingUsernameAttribute_fails() async throws {
        let sut = try XCTUnwrap(initialisePublicClientApplication(
            clientIdType: .codeAndAttributesUsername,
            customAuthorityURLFormat: .tenantSubdomainTenantId
        ))
        let existingUsername = try XCTUnwrap(retrieveUsernameForSignInCode())
        XCTAssertFalse(existingUsername.isEmpty)

        let password = generateRandomPassword()
        let username = await createEmailProviderAccount(password: password)
        guard !username.isEmpty else {
            return
        }
        XCTAssertNotEqual(username, existingUsername)

        var attributes = AttributesStub.allAttributes
        attributes["username"] = existingUsername
        attributes["displayName"] = "Native Auth E2E User"
        let parameters = MSALNativeAuthSignUpParametersV2(username: username)
        parameters.attributes = attributes
        parameters.correlationId = correlationId
        let signUpResponseExp = expectation(description: "sign-up response with existing username attribute")
        let delegate = SignUpV2DelegateSpy(expectation: signUpResponseExp)

        markEmailCheckpoint()
        sut.signUpV2(parameters: parameters, delegate: delegate)
        await fulfillment(of: [signUpResponseExp])
        try skipIfEmailOTPThrottled(delegate.error)

        if delegate.onCodeRequiredCalled {
            let state = try XCTUnwrap(delegate.codeRequiredState)
            let retrievedCode = await retrieveCodeFor(email: username, password: password)
            let code = try XCTUnwrap(retrievedCode)
            let verificationResponseExp = expectation(description: "response after email verification")
            delegate.reset(expectation: verificationResponseExp)
            state.submitCode(code, delegate: delegate)
            await fulfillment(of: [verificationResponseExp])
            try skipIfEmailOTPThrottled(delegate.error)
        }

        XCTAssertTrue(delegate.onFlowErrorCalled)
        XCTAssertEqual(delegate.scenario, .signUp)
        XCTAssertEqual(delegate.error?.isInvalidAttributes, true)
        XCTAssertFalse(delegate.onSignInAfterSignUpRequiredCalled)
        XCTAssertFalse(delegate.onFlowCompletedCalled)
        XCTAssertNil(delegate.existingAccountCodeRequiredState)
        XCTAssertNil(delegate.result)
    }

    // Use case 2.1.7. Sign up - with Email & Password, User already exists with given email as social account
    @MainActor
    func test_signUpWithEmailPassword_socialAccount_fails() async throws {
        throw XCTSkip("Skipping test as it requires a Social account, not present in MSIDLAB")
    }

    // Use case 2.1.8. Sign up - with Email & OTP, Developer makes a request with invalid format email address
    @MainActor
    func test_signUpWithEmailPassword_invalidEmailFormat_fails() async throws {
        guard let sut = initialisePublicClientApplication(
            clientIdType: .code,
            customAuthorityURLFormat: .tenantSubdomainTenantId
        ) else {
            XCTFail("Missing information")
            return
        }

        let signUpFailureExp = expectation(description: "sign-up with invalid email format fails")
        let delegate = SignUpV2DelegateSpy(expectation: signUpFailureExp)
        let parameters = MSALNativeAuthSignUpParametersV2(username: "invalid")
        parameters.correlationId = correlationId

        sut.signUpV2(parameters: parameters, delegate: delegate)

        await fulfillment(of: [signUpFailureExp])

        XCTAssertTrue(delegate.onFlowErrorCalled)
        let scenario = delegate.scenario
        XCTAssertEqual(scenario, .signUp)
        XCTAssertEqual(delegate.error?.isGeneralError, true)
    }

    // Hero Scenario 2.1.9. Sign up – without automatic sign in (Email & Email OTP)
    @MainActor
    func test_signUpWithoutAutomaticSignIn() async throws {
        guard let sut = initialisePublicClientApplication(
            clientIdType: .code,
            customAuthorityURLFormat: .tenantSubdomainTenantId
        ) else {
            XCTFail("Missing information")
            return
        }

        let password = generateRandomPassword()
        let usernameOTP = await createEmailProviderAccount(password: password)
        guard !usernameOTP.isEmpty else {
            return
        }

        let codeRequiredExp = expectation(description: "code required")
        let delegate = SignUpV2DelegateSpy(expectation: codeRequiredExp)
        let parameters = MSALNativeAuthSignUpParametersV2(username: usernameOTP)
        parameters.correlationId = correlationId

        markEmailCheckpoint()
        sut.signUpV2(parameters: parameters, delegate: delegate)

        await fulfillment(of: [codeRequiredExp])
        try skipIfEmailOTPThrottled(delegate.error)

        guard delegate.onCodeRequiredCalled,
              let codeRequiredState = delegate.codeRequiredState
        else {
            XCTFail("OTP not sent")
            return
        }
        checkCodeRequired(delegate)

        guard let code = await retrieveCodeFor(email: usernameOTP, password: password) else {
            XCTFail("OTP code not retrieved from email")
            return
        }

        let signInAfterSignUpRequiredExp = expectation(description: "sign in after sign up required")
        delegate.reset(expectation: signInAfterSignUpRequiredExp)
        codeRequiredState.submitCode(code, delegate: delegate)

        await fulfillment(of: [signInAfterSignUpRequiredExp])

        XCTAssertTrue(delegate.onSignInAfterSignUpRequiredCalled)
        let scenario = delegate.scenario
        XCTAssertEqual(scenario, .signUp)
        XCTAssertNotNil(delegate.signInAfterSignUpState)
        XCTAssertFalse(delegate.onFlowCompletedCalled)
    }

    @MainActor
    private func checkCodeRequired(_ delegate: SignUpV2DelegateSpy) {
        let scenario = delegate.scenario
        let isEmailType = delegate.channelTargetType?.isEmailType
        let isSentToEmpty = delegate.sentTo?.isEmpty
        let codeLength = delegate.codeLength

        XCTAssertEqual(scenario, .signUp)
        XCTAssertEqual(isEmailType, true)
        XCTAssertFalse(isSentToEmpty ?? true)
        XCTAssertGreaterThan(codeLength, 0)
    }

    @MainActor
    private func continueSignInAfterSignUp(
        state: MSALNativeAuthSignInAfterSignUpState,
        delegate: SignUpV2DelegateSpy,
        username: String
    ) async throws {
        let flowCompletedExp = expectation(description: "sign in after sign up completed")
        delegate.reset(expectation: flowCompletedExp)

        state.signIn(delegate: delegate)

        await fulfillment(of: [flowCompletedExp])

        XCTAssertTrue(delegate.onFlowCompletedCalled)
        let scenario = delegate.scenario
        XCTAssertEqual(scenario, .signUp)
        XCTAssertNotNil(delegate.result?.idToken)
        XCTAssertEqual(delegate.result?.account.username?.lowercased(), username.lowercased())
    }
}
