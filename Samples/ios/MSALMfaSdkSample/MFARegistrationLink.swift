// Copyright (c) Microsoft Corporation.
// All rights reserved.
//
// This code is licensed under the MIT License.
// See the LICENSE file in the project root for more information.

import Foundation

enum MFARegistrationLink
{
    enum Failure: Error
    {
        case unexpectedHTTPSRegistrationLink
        case unexpectedRegistrationHost
        case unexpectedRegistrationPath
        case unexpectedRegistrationURLComponents
    }

    private static let loginHosts = ["login.microsoftonline.com", "login.microsoftonline.us", "login.chinacloudapi.cn"]
    private static let activationPath = "/authenticatorApp/activateAccount"
    private static let activationHost = "activate_account"
    private static let httpsPort = 443

    // The caller checks the custom scheme: the sample's scheme depends on its build configuration.
    static func validateRoute(_ url: URL) throws
    {
        guard url.user == nil, url.password == nil, url.fragment == nil,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else
        {
            throw Failure.unexpectedRegistrationURLComponents
        }

        func uniqueValue(_ name: String) -> String?
        {
            let values = items.filter { $0.name == name }
            return values.count == 1 ? values.first?.value : nil
        }

        guard uniqueValue("code")?.isEmpty == false, uniqueValue("url")?.isEmpty == false else
        {
            throw Failure.unexpectedRegistrationURLComponents
        }

        if url.scheme?.lowercased() == "https"
        {
            guard let host = url.host?.lowercased(), loginHosts.contains(host), url.port == nil || url.port == httpsPort,
                  url.path(percentEncoded: true).caseInsensitiveCompare(activationPath) == .orderedSame,
                  uniqueValue("accountType")?.lowercased() == "mfa" else
            {
                throw Failure.unexpectedHTTPSRegistrationLink
            }
            return
        }

        guard url.host?.lowercased() == activationHost else { throw Failure.unexpectedRegistrationHost }
        guard url.path(percentEncoded: true).isEmpty else { throw Failure.unexpectedRegistrationPath }
        guard url.port == nil else { throw Failure.unexpectedRegistrationURLComponents }
    }
}
