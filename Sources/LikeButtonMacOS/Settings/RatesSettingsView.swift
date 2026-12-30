// SPDX-License-Identifier: GPL-3.0-only

import Charts
import Foundation
import LikeButtonCore
import LikeButtonHost
import Observation
import SwiftUI

/// The counts of reaction rates as the Rates pane shows them, read from the file the
/// browser's host adds to. They are read when the pane asks and when the host says it
/// added, never kept apart from the file.
@MainActor
@Observable
final class ReactionRateModel {
    let file: ReactionRateFile
    /// Today, as the pane names the days of a while.
    let today: () -> CalendarDay
    private(set) var tally: ReactionRateTally

    init(file: ReactionRateFile, today: @escaping () -> CalendarDay = { CalendarDay(Date()) }) {
        self.file = file
        self.today = today
        tally = file.tally()
    }

    /// Reads the file again.
    func reload() {
        let read = file.tally()
        if read != tally { tally = read }
    }

    /// Removes every count, as the person asks to.
    func removeAll() {
        try? file.removeAll()
        reload()
    }

    /// The counts of each site over a period ending today.
    func summary(of period: RatePeriod) -> [SiteRates] {
        let last = today()
        let first = period.days.map { last.adding(days: 1 - $0) } ?? tally.firstDay ?? last
        return tally.summary(from: first, through: last)
    }

    /// The rate of each site's first reaction on each day of the last `count` days with
    /// anything seen, for the chart: a point to a day and site.
    func daily(days count: Int) -> [DailyRate] {
        let last = today()
        return tally.entries.compactMap { entry in
            guard entry.day > last.adding(days: -count), entry.day <= last, entry.seen > 0,
                  let first = ExternalReaction.reactions(on: entry.site).first
            else { return nil }
            return DailyRate(
                day: entry.day, site: entry.site,
                rate: Double(entry.given[first, default: 0]) / Double(entry.seen)
            )
        }
    }
}

/// A point of the chart: the rate of a site's first reaction on one day.
struct DailyRate: Identifiable, Equatable {
    var day: CalendarDay
    var site: ExternalReaction.Site
    var rate: Double
    var id: String { "\(day) \(site.rawValue)" }

    /// The day at noon in the person's calendar, where the chart places it.
    var date: Date {
        Calendar.current.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12)) ?? Date()
    }
}

/// How far back the Rates pane adds the counts up.
enum RatePeriod: String, CaseIterable, Identifiable {
    case today, week, month, all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: String(localized: "Today", bundle: .module)
        case .week: String(localized: "7 Days", bundle: .module)
        case .month: String(localized: "30 Days", bundle: .module)
        case .all: String(localized: "All", bundle: .module, comment: "The whole time counted")
        }
    }

    /// The days it takes in, today among them; nil for every day counted.
    var days: Int? {
        switch self {
        case .today: 1
        case .week: 7
        case .month: 30
        case .all: nil
        }
    }
}

/// The Rates pane: the switch of the count of posts seen, and the share of the posts
/// seen on each site that were given each of its reactions.
struct RatesSettingsView: View {
    @Bindable var recording: RecordingController
    let rates: ReactionRateModel
    @State private var period: RatePeriod = .week
    @State private var isConfirmingRemoval = false

    /// What the switch of the count is called.
    static let countingTitle = String(localized: "Count Posts Seen", bundle: .module)
    /// What the switch says it does.
    static let countingNote = String(localized: "Counts the posts you see on X, Bluesky and Reddit in the browser, and the ones you react to there, for the share you react to. A post is seen once most of it has been on the screen for a second, and counts once a day.", bundle: .module)
    /// What the pane says is kept.
    static let keptNote = String(localized: "Only the numbers are kept, by day and site, not which posts were seen. Nothing is counted in a private window. The extension’s toolbar button has the same switch.", bundle: .module)
    /// What the pane says while nothing is counted.
    static let nothingCountedNote = String(localized: "Nothing has been counted yet. Turn on the count, then browse X, Bluesky or Reddit with the extension.", bundle: .module)

    /// A rate as the pane writes it.
    static func percentage(_ rate: Double) -> String {
        rate.formatted(.percent.precision(.fractionLength(rate < 0.1 ? 1 : 0)))
    }

    /// What a row says of a reaction: how many were given of how many posts seen, then the rate.
    static func line(_ external: ExternalReaction, in rates: SiteRates) -> String {
        let given = rates.given[external, default: 0]
        let rate = rates.rate(of: external).map(percentage) ?? "–"
        return String(localized: "\(given.formatted()) of \(rates.seen.formatted()) · \(rate)", bundle: .module, comment: "Reactions given, posts seen, and the share as a percentage")
    }

    var body: some View {
        let summary = rates.summary(of: period)
        let daily = rates.daily(days: 30)
        Form {
            Section {
                Toggle(isOn: $recording.countsPostsSeen) {
                    Text(Self.countingTitle)
                    Text(Self.countingNote)
                }
            } footer: {
                Text(Self.keptNote).fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Picker(String(localized: "Period", bundle: .module), selection: $period) {
                    ForEach(RatePeriod.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if summary.isEmpty {
                    Text(Self.nothingCountedNote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(summary, id: \.site) { site in
                    LabeledContent {
                        Text(String(localized: "\(site.seen.formatted()) seen", bundle: .module)).monospacedDigit()
                    } label: {
                        Text(site.site.name).fontWeight(.semibold)
                    }
                    ForEach(site.reactions, id: \.self) { external in
                        LabeledContent(external.gesture.localizedRecordTitle) {
                            Text(Self.line(external, in: site)).monospacedDigit()
                        }
                        .accessibilityLabel(Text(verbatim: "\(external.localizedRecordTitle): \(Self.line(external, in: site))"))
                    }
                }
            } header: {
                Text(String(localized: "Reaction Rates", bundle: .module))
            }
            if Set(daily.map(\.day)).count > 1 {
                Section(String(localized: "By Day, Past 30 Days", bundle: .module)) {
                    Chart(daily) { point in
                        LineMark(x: .value(String(localized: "Day", bundle: .module), point.date, unit: .day), y: .value(String(localized: "Rate", bundle: .module), point.rate))
                            .foregroundStyle(by: .value(String(localized: "Site", bundle: .module), point.site.name))
                        PointMark(x: .value(String(localized: "Day", bundle: .module), point.date, unit: .day), y: .value(String(localized: "Rate", bundle: .module), point.rate))
                            .foregroundStyle(by: .value(String(localized: "Site", bundle: .module), point.site.name))
                    }
                    .chartYAxis {
                        AxisMarks { value in
                            AxisGridLine()
                            AxisValueLabel { if let rate = value.as(Double.self) { Text(Self.percentage(rate)) } }
                        }
                    }
                    .frame(height: 160)
                    .accessibilityLabel(String(localized: "The share of posts given each site’s first reaction, by day", bundle: .module))
                }
            }
            if rates.tally.firstDay != nil {
                Section {
                    HStack {
                        Spacer()
                        Button(String(localized: "Remove All Counts…", bundle: .module)) { isConfirmingRemoval = true }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { rates.reload() }
        .confirmationDialog(String(localized: "Remove every count of posts seen and reactions given?", bundle: .module), isPresented: $isConfirmingRemoval) {
            Button(String(localized: "Remove All Counts", bundle: .module), role: .destructive) { rates.removeAll() }
        } message: {
            Text(String(localized: "The rates start again from nothing. What is recorded in the history stays.", bundle: .module))
        }
    }
}
