//
//  PromoCloudEventProvider.swift
//
//  Copyright 2024-2025 Timothy Oliver. All rights reserved.
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to
//  deal in the Software without restriction, including without limitation the
//  rights to use, copy, modify, merge, publish, distribute, sublicense, and/or
//  sell copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in
//  all copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
//  OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
//  WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR
//  IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

import Foundation
import CloudKit
import CryptoKit
import ImageIO
import UIKit

/// Displays an eligible announcement from the app's public CloudKit database.
/// Prefers higher priorities, then the nearest expiration date, then newer records.
///
/// This provider expects a specific record type to be configured inside this app's CloudKit instance.
/// The record's parameters are:
///
/// Name:
///         PromoEvent       (String) - Default record type, configurable for separate event streams.
/// Schema:
///         recordName       (Ref)    - (Queryable) CloudKit metadata identifying the record.
///         title            (String) - Required, nonblank title shown at the top in bold text.
///         subtitle         (String) - Smaller text below the heading. (Optional)
///         thumbnail        (Asset)  - An image that may be shown alongside the heading and byline. (Optional)
///         badge            (String) - Use `live` for a LIVE badge on the thumbnail. Other values are ignored. (Optional)
///         url              (String) - Destination opened when the user taps the view. (Optional)
///         type             (String) - Must be queryable when filtering by event category. (Optional)
///         startDate        (Date)   - Earliest eligible time, inclusive. (Optional)
///         expirationDate   (Date)   - (Sortable) Event is hidden at this time. (Optional)
///         priority         (Int64)  - Higher values win. Defaults to zero. (Optional)
///         localDurationHours (Int64) - Positive hours from first display on this device. (Optional)
///         localDuration    (Int64)  - Legacy positive hours from first eligible query. (Optional)
///         maxVersion       (String) - Highest eligible app version, inclusive. (Optional)
///         minVersion       (String) - Lowest eligible app version, inclusive. (Optional)
///
/// At equal priority, expiring events take precedence over events without an expiration date.
/// Scheduling and audience filters run locally. A positive `localDurationHours` overrides
/// `localDuration` and uses a separate first-display date. Older clients only read `localDuration`.
/// The earliest of the server and local deadlines always applies.
///

@objc(PMKPromoCloudEventProvider)
public class PromoCloudEventProvider: NSObject, PromoProvider {

    // Constants for the name of records/properties in CloudKit
    struct Constants {
        // Property names in CloudKit
        static let title = "title"
        static let subtitle = "subtitle"
        static let url = "url"
        static let type = "type"
        static let minVersion = "minVersion"
        static let maxVersion = "maxVersion"
        static let priority = "priority"
        static let startDate = "startDate"
        static let localDurationHours = "localDurationHours"
        static let localDuration = "localDuration"
        static let thumbnail = "thumbnail"
        static let badge = "badge"
        static let expirationDate = "expirationDate"
    }

    // The CloudKit record type name that this provider queries (eg "PromoEvent")
    private let recordType: String

    // An optional string to narrow the query to a specific event category within the record type
    private let eventType: String?

    // The CloudKit-facing data source. Production uses `PromoCloudKitDataSource`; tests inject a stub.
    private let dataSource: PromoCloudEventDataSource

    // Opens the displayed notice's destination. Tests inject a handler without leaving the app.
    private let openURL: (URL) -> Void

    // A cache for persisting record access dates and thumbnail images between sessions
    private let cache = PromoCache()
    private let cacheContainerIdentifier: String

    // All mutable provider state belongs to this queue. UIKit composition remains on the caller's main thread.
    private let stateQueue = DispatchQueue(label: "dev.tim.PromoKit.CloudEventState")

    // The maximum display size for this provider's content view
    private let maximumSize: CGSize = CGSize(width: 450, height: 75)

    // The result handler captured at the start of a fetch and called when the fetch resolves
    private var resultHandler: PromoProviderContentFetchHandler?

    // Replaced on each fetch to invalidate callbacks from previous requests.
    private var fetchToken: UUID?

    // Keep the visible notice separate from its replacement until the host swaps views.
    private struct Notice {
        let record: CKRecord
        let expirationDate: Date?
    }
    private var candidates: [(record: CKRecord, fetched: Bool)] = []
    private var pendingStartDate: Date?
    private var nextStartDate: Date?
    private var allowedEventTypes: Set<String>?
    private var resolvedNotice: Notice?
    private var displayedNotice: Notice?
    private var displayedURL: URL?

    // The decoded thumbnail image for the current record, loaded from cache or downloaded
    private var thumbnail: UIImage?

    /// Record names the host has chosen to hide during eligibility checking.
    /// Objective-C callers configure this set with `setHiddenRecordNames(_:)`.
    public var hiddenRecordNames: Set<String> { stateQueue.sync { hiddenRecordNamesStorage } }
    private var hiddenRecordNamesStorage: Set<String> = []

    @objc public func setHiddenRecordNames(_ recordNames: [String]) {
        stateQueue.sync { hiddenRecordNamesStorage = Set(recordNames) }
    }

    /// Optionally restrict notices to these exact, case-sensitive types on the next fetch.
    /// Nil accepts all types, an empty list accepts none. With a list, untyped and
    /// unknown records are excluded. The existing server-side category filter still applies.
    @objc public func setAllowedEventTypes(_ eventTypes: [String]?) {
        stateQueue.sync { allowedEventTypes = eventTypes.map { Set($0) } }
    }

    /// Earliest future start for an otherwise eligible notice in the last completed fetch,
    /// including when there is no current notice. Hosts can reload the slot at this time.
    @objc public var nextEligibleStartDate: Date? {
        stateQueue.sync { nextStartDate }
    }

    /// The displayed notice's identity, preserved while a replacement loads.
    /// Before the first display, returns the first fully resolved notice's identity.
    @objc public var currentRecordName: String? {
        stateQueue.sync { (displayedNotice ?? resolvedNotice)?.record.recordID.recordName }
    }

    /// The event type of `currentRecordName`, or nil for an untyped notice.
    @objc public var currentEventType: String? {
        stateQueue.sync { (displayedNotice ?? resolvedNotice)?.record[Constants.type] as? String }
    }

    /// The earlier of the server and local deadlines for `currentRecordName`.
    /// Returns nil for a notice without a time limit or when there is no notice.
    @objc public var currentRecordExpirationDate: Date? {
        stateQueue.sync { (displayedNotice ?? resolvedNotice)?.expirationDate }
    }

    // MARK: - Init

    /// Creates a provider for a record type in a public CloudKit database.
    /// - Parameters:
    ///   - recordType: The record type to query. Defaults to `PromoEvent`.
    ///   - containerIdentifier: The container identifier, or nil for the app's default container.
    ///   - eventType: An optional category to filter within the record type.
    public convenience init(recordType: String = "PromoEvent",
                            containerIdentifier: String? = nil,
                            eventType: String? = nil) {
        self.init(recordType: recordType,
                  eventType: eventType,
                  dataSource: PromoCloudKitDataSource(containerIdentifier: containerIdentifier))
    }

    /// Designated initializer that accepts injected dependencies without exposing them publicly.
    internal init(recordType: String,
                  eventType: String?,
                  dataSource: PromoCloudEventDataSource,
                  openURL: @escaping (URL) -> Void = { url in
                      UIApplication.shared.open(url, options: [:], completionHandler: nil)
                  }) {
        self.recordType = recordType
        self.eventType = eventType
        self.dataSource = dataSource
        self.cacheContainerIdentifier = dataSource.containerIdentifier ?? "<default>"
        self.openURL = openURL
    }

    public func fetchNewContent(for promoView: PromoView,
                                with resultHandler: @escaping PromoProviderContentFetchHandler) {
        stateQueue.sync {
            self.resultHandler = resultHandler
            candidates.removeAll()
            pendingStartDate = nil
            resolvedNotice = nil
            thumbnail = nil
            fetchToken = UUID()
            fetchLatestEventRecordID()
        }
    }

    public func contentView(for promoView: PromoView) -> PromoContentView {
        let (record, thumbnail, url): (CKRecord?, UIImage?, URL?) = stateQueue.sync {
            displayedNotice = resolvedNotice.map { notice in
                Notice(record: notice.record, expirationDate: expirationDate(for: notice.record, at: Date(), displaying: true))
            }
            let record = displayedNotice?.record
            if let urlString = record?[Constants.url] as? String,
               let url = URL(string: urlString), url.scheme != nil {
                displayedURL = url
            } else {
                displayedURL = nil
            }
            return (record, self.thumbnail, displayedURL)
        }
        let contentView = promoView.dequeueContentView(for: PromoTableListContentView.self)
        contentView.preferredSize = maximumSize

        if let heading = record?[Constants.title] as? String {
            let byline = record?[Constants.subtitle] as? String
            let badge = (record?[Constants.badge] as? String).flatMap(PromoTableListContentView.Badge.init(rawValue:))
            contentView.configure(title: heading, detailText: byline, footnote: url?.host, image: thumbnail, badge: badge)
        }
        return contentView
    }

    public func preferredContentSize(fittingSize: CGSize, for promoView: PromoView) -> CGSize {
        CGSize(width: min(maximumSize.width, fittingSize.width),
               height: min(maximumSize.height, fittingSize.height))
    }

    public func didTapUpInside(promoView: PromoView, with touch: UITouch) {
        let url = stateQueue.sync { displayedURL }
        guard let url else { return }
        openURL(url)
    }

    // MARK: - Private

    /// Performs a CloudKit query to find the highest-ranked eligible event.
    /// Fetches only the lightweight metadata fields needed for eligibility checking.
    private func fetchLatestEventRecordID() {
        // Capture the token for this fetch so callbacks from a previous fetch are ignored
        let token = fetchToken

        // CloudKit does not support OR predicates. Query the event category and
        // check expiration locally so records without an expiration date remain eligible.
        let predicate = Self.eventQueryPredicate(eventType: eventType)
        let query = CKQuery(recordType: recordType, predicate: predicate)
        query.sortDescriptors = [NSSortDescriptor(key: Constants.expirationDate, ascending: true)]

        // Hand the query off to the data source so production code talks to CloudKit while
        // tests can vend canned records without going through the network.
        dataSource.performQuery(query, desiredKeys: desiredKeys()) { [weak self] record in
            self?.stateQueue.async { [weak self] in
                guard let self, self.fetchToken == token else { return }
                if self.eligibleNotice(for: record) != nil {
                    self.candidates.append((record, false))
                }
            }
        } completion: { [weak self] error in
            self?.stateQueue.async { [weak self] in
                guard let self, self.fetchToken == token else { return }
                self.recordQueryDidComplete(error: error, token: token)
            }
        }
    }

    /// Apply the same checks to the lightweight query result and the full record.
    private func eligibleNotice(for record: CKRecord) -> Notice? {
        guard let title = record[Constants.title] as? String,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !hiddenRecordNamesStorage.contains(record.recordID.recordName),
              isCurrentAppVersionEligible(for: record) else { return nil }

        if let eventType, !eventType.isEmpty {
            // CloudKit's equality comparisons for strings are case-insensitive.
            guard let recordType = record[Constants.type] as? String,
                  recordType.caseInsensitiveCompare(eventType) == .orderedSame else { return nil }
        }
        if let allowedEventTypes {
            guard let type = record[Constants.type] as? String, allowedEventTypes.contains(type) else { return nil }
        }

        let now = Date()
        let start = record[Constants.startDate] as? Date
        let expiration = expirationDate(for: record, at: now, displaying: false)
        if let expiration, expiration <= max(start ?? now, now) { return nil }
        if let start, start > now {
            pendingStartDate = min(pendingStartDate ?? start, start)
            return nil
        }
        return Notice(record: record, expirationDate: expiration)
    }

    /// An old query timestamp must never shorten a first-display window. Reading a
    /// previously started window is safe during ranking, even for scheduled events.
    private func expirationDate(for record: CKRecord, at now: Date, displaying: Bool) -> Date? {
        let serverEnd = record[Constants.expirationDate] as? Date
        let displayHours = record[Constants.localDurationHours] as? Int64 ?? 0
        let hours = displayHours > 0 ? displayHours : (record[Constants.localDuration] as? Int64 ?? 0)
        guard hours > 0 else { return serverEnd }

        let key = cacheKey(for: record.recordID) + (displayHours > 0 ? ".firstDisplay" : "")
        let anchor: Date
        if let cached = cache.date(forKey: key, fromObject: self) {
            anchor = cached
        } else {
            guard displaying || displayHours <= 0,
                  (record[Constants.startDate] as? Date ?? now) <= now,
                  serverEnd.map({ $0 > now }) ?? true else { return serverEnd }
            cache.setDate(now, forKey: key, fromObject: self)
            anchor = now
        }
        // Convert before multiplying so even Int64.max hours cannot overflow.
        let localEnd = anchor.addingTimeInterval(TimeInterval(hours) * 3_600)
        return min(serverEnd ?? localEnd, localEnd)
    }

    /// Returns whether the current app version satisfies the min/max version constraints stored in the record.
    private func isCurrentAppVersionEligible(for record: CKRecord) -> Bool {
        let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: kCFBundleVersionKey as String) as? String
        guard let currentVersion else { return true }

        let minVersion = record[Constants.minVersion] as? String
        let maxVersion = record[Constants.maxVersion] as? String
        return Self.isVersionEligible(currentVersion, minVersion: minVersion, maxVersion: maxVersion)
    }

    static func isVersionEligible(_ currentVersion: String,
                                  minVersion: String? = nil,
                                  maxVersion: String? = nil) -> Bool {
        let currentVersion = currentVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !currentVersion.isEmpty else { return true }

        let minVersion = minVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let minVersion, !minVersion.isEmpty,
           currentVersion.compare(minVersion, options: .numeric) == .orderedAscending {
            return false
        }

        let maxVersion = maxVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let maxVersion, !maxVersion.isEmpty,
           currentVersion.compare(maxVersion, options: .numeric) == .orderedDescending {
            return false
        }

        return true
    }

    /// Called when the CloudKit record query operation completes.
    /// - Parameters:
    ///   - error: An error, if any occurred during the query.
    ///   - token: The fetch token captured at query start, used to detect stale completions.
    private func recordQueryDidComplete(error: Error?, token: UUID?) {
        // Assume the query completed with zero results
        var result: PromoProviderFetchContentResult = .noContentAvailable

        // Errors can occur if CloudKit isn't configured correctly.
        // Expose these errors to the developer so they can fix this.
        if let error {
#if DEBUG
            print("PromoKit.PromoCloudEventProvider: \(error)")
#endif
            result = .fetchRequestFailed
        }

        // Keep alternatives in priority order across all query pages, best last
        // so that a withdrawn notice can be skipped in constant time.
        if !candidates.isEmpty {
            candidates.sort { Self.isRecordPreferred($1.record, over: $0.record) }
            prepareNextRecordForDisplay(token: token)
            return
        }

        // Otherwise, we can terminate out here.
        // CloudKit blocks are called in the background, so we have to manually go back to the main thread
        handleResult(result)
    }

    /// Only request assets for the best remaining candidate.
    private func prepareNextRecordForDisplay(token: UUID?) {
        guard let candidate = candidates.popLast() else {
            handleResult(.noContentAvailable)
            return
        }
        if candidate.fetched {
            if let notice = eligibleNotice(for: candidate.record) {
                resolve(notice, cacheThumbnail: true)
            } else {
                prepareNextRecordForDisplay(token: token)
            }
            return
        }
        dataSource.fetchRecord(withID: candidate.record.recordID) { [weak self] record, error in
            self?.stateQueue.async { [weak self] in
                guard let self, self.fetchToken == token else { return }

                // A transient failure can use the query snapshot. A deletion or
                // changed eligibility must yield to another notice instead.
                let fetchedRecord = error == nil ? record : nil
                guard (error as? CKError)?.code != .unknownItem,
                      let notice = self.eligibleNotice(for: fetchedRecord ?? candidate.record) else {
                    self.prepareNextRecordForDisplay(token: token)
                    return
                }

                // Priority or expiry may have changed between the query and full fetch.
                // Retain a demoted record in case its replacement was withdrawn.
                if let fetchedRecord, let next = self.candidates.last,
                   Self.isRecordPreferred(next.record, over: fetchedRecord) {
                    self.candidates.append((fetchedRecord, true))
                    self.candidates.sort { Self.isRecordPreferred($1.record, over: $0.record) }
                    self.prepareNextRecordForDisplay(token: token)
                    return
                }
                self.resolve(notice, cacheThumbnail: fetchedRecord != nil)
            }
        }
    }

    private func resolve(_ notice: Notice, cacheThumbnail: Bool) {
        resolvedNotice = notice
        thumbnail = thumbnailImage(for: notice.record, fetchedFullRecord: cacheThumbnail)
        handleResult(.contentAvailable)
    }

    private func thumbnailImage(for record: CKRecord, fetchedFullRecord: Bool) -> UIImage? {
        let cacheURL = cache.fileURL(forKey: cacheKey(for: record.recordID), fromObject: self)
        if fetchedFullRecord {
            // Only an absent field on a full record confirms removal. Never redisplay
            // the old image on this fetch, even if deleting the cache file failed.
            guard let value = record[Constants.thumbnail] else {
                Self.replaceCachedFile(at: cacheURL, with: nil)
                return nil
            }
            // An asset without a staged file is unavailable. Keep the previous image.
            if let sourceURL = (value as? CKAsset)?.fileURL {
                Self.replaceCachedFile(at: cacheURL, with: sourceURL, validating: Self.isValidThumbnail)
            }
        }
        return UIImage(contentsOfFile: cacheURL.path)
    }

    /// Reject truncated headers and readable non-images before replacing the last
    /// good copy. Force a small decode of the image itself, ignoring embedded previews.
    private static func isValidThumbnail(_ data: Data) -> Bool {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0, CGImageSourceGetStatus(source) == .statusComplete else {
            return false
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil
            && CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }

    /// Calls the result handler on the main thread
    /// - Parameter result: The final content discovery result
    private func handleResult(_ result: PromoProviderFetchContentResult) {
        guard let handler = resultHandler else { return }
        nextStartDate = pendingStartDate
        candidates.removeAll()
        resultHandler = nil
        DispatchQueue.main.async {
            handler(result)
        }
    }

    /// Specifies all of the keys we want to have downloaded from CloudKit, excluding the thumbnail
    /// - Returns: An array of all of the desired keys to download
    private func desiredKeys() -> [String] {
        return ["recordName",
                Constants.title,
                Constants.subtitle,
                Constants.badge,
                Constants.url,
                Constants.type,
                Constants.startDate,
                Constants.priority,
                Constants.expirationDate,
                Constants.localDurationHours,
                Constants.localDuration,
                Constants.minVersion,
                Constants.maxVersion]
    }
}

extension PromoCloudEventProvider {

    /// Record names are unique only within a container and zone. Use a stable,
    /// file-safe key for both access dates and assets across provider instances.
    func cacheKey(for recordID: CKRecord.ID) -> String {
        let components = [cacheContainerIdentifier, "public", recordID.zoneID.ownerName,
                          recordID.zoneID.zoneName, recordID.recordName]
        let identity = components.map { "\($0.utf8.count):\($0)" }.joined()
        let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        // Unscoped legacy entries have no reliable container identity and are not reused.
        return "CloudKit.\(digest)"
    }

    static func eventQueryPredicate(eventType: String?) -> NSPredicate {
        if let eventType, !eventType.isEmpty {
            return NSPredicate(format: "type == %@", eventType)
        }
        return NSPredicate(format: "TRUEPREDICATE")
    }

    static func isRecordPreferred(_ record: CKRecord, over currentRecord: CKRecord?) -> Bool {
        guard let currentRecord else { return true }

        let priority = record[Constants.priority] as? Int64 ?? 0
        let currentPriority = currentRecord[Constants.priority] as? Int64 ?? 0
        if priority != currentPriority { return priority > currentPriority }

        let recordExpirationDate = record[Constants.expirationDate] as? Date
        let currentExpirationDate = currentRecord[Constants.expirationDate] as? Date
        switch (recordExpirationDate, currentExpirationDate) {
        case let (recordExpirationDate?, currentExpirationDate?):
            if recordExpirationDate != currentExpirationDate {
                return recordExpirationDate < currentExpirationDate
            }
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        case (nil, nil):
            break
        }

        let recordCreationDate = record.creationDate ?? .distantPast
        let currentCreationDate = currentRecord.creationDate ?? .distantPast
        if recordCreationDate != currentCreationDate {
            return recordCreationDate > currentCreationDate
        }

        return record.recordID.recordName < currentRecord.recordID.recordName
    }

    static func replaceCachedFile(at cacheURL: URL, with sourceURL: URL?,
                                  validating isValid: (Data) -> Bool = { _ in true }) {
        let fileManager = FileManager.default
        guard let sourceURL else {
            try? fileManager.removeItem(at: cacheURL)
            return
        }
        guard sourceURL.standardizedFileURL != cacheURL.standardizedFileURL else { return }

        do {
            let data = try Data(contentsOf: sourceURL)
            guard isValid(data) else { return }
            try data.write(to: cacheURL, options: .atomic)
            try? fileManager.removeItem(at: sourceURL)
        } catch {
            // A failed read or replacement leaves the previous cached image available.
        }
    }
}
