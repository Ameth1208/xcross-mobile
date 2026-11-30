// SPDX-License-Identifier: AGPL-3.0-or-later
// This file has no UIKit or engine dependency so the scheduling rules can be tested on Linux.
import Foundation

struct XCrossRefreshPolicy: Sendable {
    static let standard = XCrossRefreshPolicy()
    let renewalWindow: TimeInterval = 48 * 60 * 60
    let maximumAge: TimeInterval = 5 * 24 * 60 * 60

    func isDue(expirationDate: Date, refreshedDate: Date, now: Date = Date()) -> Bool {
        expirationDate.timeIntervalSince(now) <= renewalWindow || now.timeIntervalSince(refreshedDate) >= maximumAge
    }

    func canAttempt(nextRetryDate: Date?, now: Date = Date(), manuallyRequested: Bool = false) -> Bool {
        if manuallyRequested { return true }
        guard let nextRetryDate else { return true }
        return nextRetryDate <= now
    }

    func shouldAttempt(expirationDate: Date, refreshedDate: Date, hasUnresolvedAttempt: Bool,
                       nextRetryDate: Date?, now: Date = Date(), manuallyRequested: Bool = false) -> Bool {
        let eligible = manuallyRequested || hasUnresolvedAttempt || isDue(expirationDate: expirationDate, refreshedDate: refreshedDate, now: now)
        return eligible && canAttempt(nextRetryDate: nextRetryDate, now: now, manuallyRequested: manuallyRequested)
    }

    func retryDate(failureCount: Int, expirationDate: Date, now: Date = Date()) -> Date {
        let delays: [TimeInterval] = [15 * 60, 60 * 60, 4 * 60 * 60, 12 * 60 * 60]
        let delay = delays[min(max(failureCount - 1, 0), delays.count - 1)]
        // Retain more opportunities near expiration, without a foreground retry loop.
        let availableMargin = max(15 * 60, expirationDate.timeIntervalSince(now) / 4)
        return now.addingTimeInterval(min(delay, availableMargin))
    }

    func verifiesRenewal(previousExpiration: Date, installedExpiration: Date, now: Date = Date()) -> Bool {
        installedExpiration > previousExpiration && installedExpiration > now
    }
}
