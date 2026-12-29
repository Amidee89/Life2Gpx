//
//  AvailableDaysCalendarView.swift
//  Life2Gpx
//
//  Native iOS UICalendarView picker that grays out and disables days
//  without recorded GPX data while keeping available days selectable.
//

import SwiftUI
import UIKit

enum AvailableDaysCalendarPolicy {
    static func dayKey(from components: DateComponents) -> String? {
        guard let year = components.year,
              let month = components.month,
              let day = components.day else {
            return nil
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    static func dayKey(for date: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    /// Returns true if the given day has a GPX file on disk.
    static func hasRecordedData(_ components: DateComponents, availableDayKeys: Set<String>) -> Bool {
        guard let key = dayKey(from: components) else { return false }
        return availableDayKeys.contains(key)
    }

    /// Returns true if the user is allowed to select `components` in the calendar:
    /// any day with recorded GPX data, plus Today (so users can always jump back to Today).
    static func isDateSelectable(
        _ components: DateComponents,
        availableDayKeys: Set<String>,
        today: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> Bool {
        guard let key = dayKey(from: components) else { return false }
        if availableDayKeys.contains(key) {
            return true
        }
        return key == dayKey(for: today, calendar: calendar)
    }
}

struct AvailableDaysCalendarPicker: UIViewRepresentable {
    @Binding var selectedDate: Date
    let minDate: Date
    let maxDate: Date
    let availableDayKeys: Set<String>
    let onSelectDate: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UICalendarView {
        let calendarView = UICalendarView()
        let cal = Calendar.autoupdatingCurrent
        calendarView.calendar = cal
        calendarView.locale = Locale.autoupdatingCurrent
        calendarView.fontDesign = .rounded
        calendarView.wantsDateDecorations = false
        calendarView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        calendarView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        configureDateRange(on: calendarView, calendar: cal)

        let selection = UICalendarSelectionSingleDate(delegate: context.coordinator)
        let selectedComps = cal.dateComponents([.year, .month, .day], from: selectedDate)
        selection.setSelected(selectedComps, animated: false)
        calendarView.selectionBehavior = selection
        calendarView.visibleDateComponents = selectedComps

        context.coordinator.lastAvailableDayKeys = availableDayKeys
        context.coordinator.lastSelectedKey = AvailableDaysCalendarPolicy.dayKey(for: selectedDate, calendar: cal)
        return calendarView
    }

    func updateUIView(_ calendarView: UICalendarView, context: Context) {
        context.coordinator.parent = self
        let cal = Calendar.autoupdatingCurrent
        configureDateRange(on: calendarView, calendar: cal)

        let currentSelectedKey = AvailableDaysCalendarPolicy.dayKey(for: selectedDate, calendar: cal)
        if context.coordinator.lastSelectedKey != currentSelectedKey {
            context.coordinator.lastSelectedKey = currentSelectedKey
            let selectedComps = cal.dateComponents([.year, .month, .day], from: selectedDate)
            if let singleSelection = calendarView.selectionBehavior as? UICalendarSelectionSingleDate {
                singleSelection.setSelected(selectedComps, animated: true)
            }
            calendarView.setVisibleDateComponents(selectedComps, animated: true)
        }

        if context.coordinator.lastAvailableDayKeys != availableDayKeys {
            context.coordinator.lastAvailableDayKeys = availableDayKeys
            let selectedComps = cal.dateComponents([.year, .month, .day], from: selectedDate)
            let refreshedSelection = UICalendarSelectionSingleDate(delegate: context.coordinator)
            refreshedSelection.setSelected(selectedComps, animated: false)
            calendarView.selectionBehavior = refreshedSelection
        }
    }

    private func configureDateRange(on calendarView: UICalendarView, calendar: Calendar) {
        let todayStart = calendar.startOfDay(for: Date())
        let start = min(calendar.startOfDay(for: minDate), calendar.startOfDay(for: selectedDate), todayStart)
        let endBase = max(calendar.startOfDay(for: maxDate), calendar.startOfDay(for: selectedDate), todayStart)
        let end = calendar.date(byAdding: DateComponents(day: 1, second: -1), to: endBase) ?? endBase
        if end >= start {
            let newRange = DateInterval(start: start, end: end)
            if calendarView.availableDateRange != newRange {
                calendarView.availableDateRange = newRange
            }
        }
    }

    final class Coordinator: NSObject, UICalendarSelectionSingleDateDelegate {
        var parent: AvailableDaysCalendarPicker
        var lastAvailableDayKeys: Set<String> = []
        var lastSelectedKey: String = ""

        init(parent: AvailableDaysCalendarPicker) {
            self.parent = parent
        }

        func dateSelection(
            _ selection: UICalendarSelectionSingleDate,
            canSelectDate dateComponents: DateComponents?
        ) -> Bool {
            guard let dateComponents else { return false }
            return AvailableDaysCalendarPolicy.isDateSelectable(
                dateComponents,
                availableDayKeys: parent.availableDayKeys
            )
        }

        func dateSelection(
            _ selection: UICalendarSelectionSingleDate,
            didSelectDate dateComponents: DateComponents?
        ) {
            guard let dateComponents,
                  let chosenDate = Calendar.autoupdatingCurrent.date(from: dateComponents) else {
                return
            }
            lastSelectedKey = AvailableDaysCalendarPolicy.dayKey(for: chosenDate)
            parent.selectedDate = chosenDate
            parent.onSelectDate()
        }
    }
}

struct AvailableDaysCalendarSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var selectedDate: Date
    let minDate: Date
    let maxDate: Date
    let availableDayKeys: Set<String>

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                AvailableDaysCalendarPicker(
                    selectedDate: $selectedDate,
                    minDate: minDate,
                    maxDate: maxDate,
                    availableDayKeys: availableDayKeys,
                    onSelectDate: {
                        dismiss()
                    }
                )
                .padding(.horizontal, 12)
                .padding(.top, 4)

                Text("\(availableDayKeys.count) recorded \(availableDayKeys.count == 1 ? "day" : "days")")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 10)
            }
            .navigationTitle("Select Date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Today") {
                        selectedDate = Date()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                    .bold()
                }
            }
        }
    }
}
