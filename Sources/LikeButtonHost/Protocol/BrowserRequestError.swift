// SPDX-License-Identifier: MIT

import Foundation
import LikeButtonCore
import SafariBridgeTransport

package enum BrowserRequestError: Error, Equatable, Sendable {
    case unreadable
    case unsupportedVersion(Int)
    /// The request names an action this version of the application does not define, as
    /// an extension newer than the application may.
    case unsupportedAction(String)
    case missingReaction
    case unknownReaction(String)
    case missingKind
    case missingContent
    case unsupportedAddress
    /// Storing failed for a reason the person can do nothing about but try again.
    case storeFailed
    /// The store refused the change, and says why (`StoreError`).
    case storeRefused(String)
    /// The application may not change the folder the store is kept in.
    case storeNotPermitted
    /// The disk the store is kept on is full.
    case storeFull
    /// The disk the store is kept on can only be read.
    case storeReadOnly
    /// The disk or cloud provider holding the store stopped answering.
    case storeNotAnswering
    /// The folder the person chose to keep the store in is not there, as on a disk not
    /// connected, so nothing is stored until it is back or another is chosen.
    case storeMissing
    /// The store is being moved to another folder, and takes nothing until that is done.
    case storeBeingMoved
    case missingExternalReaction
    case unknownExternalReaction(String)
    /// The address names nothing the external reaction is given to.
    case notSubject
    /// The record of the external reaction is turned off in the application.
    case notRecorded
    /// A request to turn a record on or off does not say which.
    case missingRecorded
    case settingNotKept
    case invalidCount
    case notCounted
    case missingCounting
    /// A check of a site's page names no site this version knows, or no finding it knows.
    case invalidSiteCheck
    /// A check of a site's page arrived while no reaction given on that site is recorded.
    case siteNotChecked
    /// A request to update the pointer capture bar configuration gave no fields to change.
    case missingCaptureBarConfiguration
    /// A host rule in a capture bar configuration patch carried an invalid hostname.
    case invalidHostRule
    /// A report of a copy does not say when it was made.
    case missingTime
    /// The application does not note where the clipboard came from.
    case originNotNoted
    /// A request to turn the noting of the clipboard's origin on or off does not say which.
    case missingNoting
    /// A temporary signed media URL could not be downloaded and had no durable fallback page.
    case mediaUnavailable
    /// Backlog Scroll Rescue requires a Pro license.
    case backlogRescueUnavailable

    /// Whether the failure is transient so a browser extension's pending replay queue should
    /// keep the transition and retry later instead of discarding it permanently.
    package var isRetryable: Bool {
        switch self {
        case .storeMissing, .storeBeingMoved, .storeNotAnswering:
            true
        default:
            false
        }
    }

    /// The text shown to the person in the browser.
    package var message: String {
        switch self {
        case .unreadable: NativeMessageTransport.unreadableRequestMessage
        // The older side is the one to update: an extension still loaded from before
        // the application was updated sends an earlier version.
        case .unsupportedVersion(let version):
            version < BrowserRequest.currentVersion
                ? "Request version \(version) is not supported. Update the browser extension."
                : "Request version \(version) is not supported. Update the application."
        case .unsupportedAction(let action):
            "This version of the application does not support \"\(action)\". Update the application."
        case .missingReaction: "The request names no reaction."
        case .unknownReaction(let identifier): "The reaction \"\(identifier)\" does not exist."
        case .missingKind: "The request does not say what to save."
        case .missingContent: "There is nothing to save."
        case .unsupportedAddress: "Only http and https addresses can be saved."
        case .storeFailed: "The item could not be stored."
        case .storeRefused(let reason): reason
        case .storeNotPermitted:
            "Universal Like Button may not change the folder your items are kept in. Check its permissions in Finder, or choose another folder in the application."
        case .storeFull: "The disk your items are kept on is full. Make room on it and try again."
        case .storeReadOnly:
            "The disk your items are kept on can only be read. Choose another folder in the application."
        case .storeNotAnswering:
            "The disk or cloud provider your items are kept on did not answer in time. Try again in a moment."
        case .storeMissing:
            "The folder your items are kept in cannot be found. Open Universal Like Button to find it or choose another."
        case .storeBeingMoved: "Your items are being moved to another folder. Try again when that is done."
        case .missingExternalReaction: "The request does not say which reaction was given."
        case .unknownExternalReaction(let identifier):
            "The reaction \"\(identifier)\" is not one this application records. Update the application."
        case .notSubject: "That address is not of something the reaction is given to, so nothing was recorded."
        case .notRecorded: "The record of that reaction is turned off in the application, so nothing was recorded."
        case .missingRecorded: "The request does not say whether to turn the record on or off."
        case .settingNotKept: "The setting could not be kept."
        case .invalidCount: "The count could not be read."
        case .notCounted: "The count of posts seen is turned off in the application, so nothing was counted."
        case .missingCounting: "The request does not say whether to turn the count on or off."
        case .invalidSiteCheck: "The check of the site could not be read."
        case .siteNotChecked: "No reaction given on that site is recorded in the application, so its check was not kept."
        case .missingCaptureBarConfiguration: "The request does not say how to update the pointer capture bar."
        case .invalidHostRule: "The host name in the capture bar rule is not valid."
        case .missingTime: "The request does not say when the copy was made."
        case .originNotNoted:
            "Noting where copies come from is turned off in the application, so nothing was noted."
        case .missingNoting: "The request does not say whether to note where copies come from."
        case .mediaUnavailable: "The media could not be downloaded from its temporary link, so nothing was saved."
        case .backlogRescueUnavailable: "Backlog rescue requires an active Pro license."
        }
    }
}

extension BrowserRequestError {
    /// What the person is told when storing failed with `error`: what to do about it when
    /// the cause is one they can act on, and that it failed when it is not.
    package static func storing(_ error: any Error) -> BrowserRequestError {
        switch error {
        case let error as BrowserRequestError: return error
        case StoreError.beingMoved: return .storeBeingMoved
        case let error as StoreError: return .storeRefused(error.errorDescription ?? BrowserRequestError.storeFailed.message)
        case LocalFileReadError.timedOut: return .storeNotAnswering
        default: break
        }
        for cause in causes(of: error) {
            switch cause {
            case .EACCES, .EPERM: return .storeNotPermitted
            case .ENOSPC: return .storeFull
            case .EROFS: return .storeReadOnly
            #if !os(Windows)
            // Windows names neither among its codes.
            case .EDQUOT: return .storeFull
            case .ETIMEDOUT: return .storeNotAnswering
            #endif
            default: continue
            }
        }
        return .storeFailed
    }

    /// The system's reasons in `error` and the errors under it, outermost first.
    private static func causes(of error: any Error) -> [POSIXErrorCode] {
        var causes: [POSIXErrorCode] = []
        var next: NSError? = error as NSError
        var depth = 0
        while let current = next, depth < 8 {
            if current.domain == NSPOSIXErrorDomain, let code = POSIXErrorCode(rawValue: Int32(current.code)) {
                causes.append(code)
            } else if current.domain == NSCocoaErrorDomain {
                switch CocoaError.Code(rawValue: current.code) {
                case .fileWriteNoPermission, .fileReadNoPermission: causes.append(.EACCES)
                case .fileWriteOutOfSpace: causes.append(.ENOSPC)
                case .fileWriteVolumeReadOnly: causes.append(.EROFS)
                default: break
                }
            }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return causes
    }
}
