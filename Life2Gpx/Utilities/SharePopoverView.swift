import SwiftUI

struct ExportedFileShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareActivityItemsBundle: Identifiable {
    let id = UUID()
    let urls: [URL]
}

// MARK: - Main Screen Share Popover (GPX | PDF, This Day | Date Range, Combine, Anonymize)

struct ShareTimelinePopoverView: View {
    let selectedDate: Date
    let minDate: Date
    let maxDate: Date
    let hasCurrentDayData: Bool
    let onExportCompleted: ([URL]) -> Void

    @State private var format: ShareExportFormat = .gpx
    @State private var rangeStartDate: Date
    @State private var rangeEndDate: Date
    @State private var combineInOneGPX: Bool = true
    @State private var anonymizeData: Bool = false
    @State private var isExporting: Bool = false
    @State private var errorMessage: String? = nil

    private static let dayDisplayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    init(
        selectedDate: Date,
        minDate: Date,
        maxDate: Date,
        hasCurrentDayData: Bool,
        onExportCompleted: @escaping ([URL]) -> Void
    ) {
        self.selectedDate = selectedDate
        self.minDate = min(minDate, selectedDate)
        self.maxDate = max(maxDate, selectedDate)
        self.hasCurrentDayData = hasCurrentDayData
        self.onExportCompleted = onExportCompleted

        let cal = Calendar.autoupdatingCurrent
        let normalizedSelected = cal.startOfDay(for: selectedDate)
        let defaultStart = max(
            cal.startOfDay(for: min(minDate, selectedDate)),
            cal.date(byAdding: .day, value: -6, to: normalizedSelected) ?? normalizedSelected
        )
        _rangeStartDate = State(initialValue: defaultStart)
        _rangeEndDate = State(initialValue: normalizedSelected)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Share Timeline", systemImage: "square.and.arrow.up")
                    .font(.headline)
                Spacer()
                if isExporting {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            // Two-way format selector: GPX | PDF
            Picker("Format", selection: $format) {
                ForEach(ShareExportFormat.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)

            // Option 1: This Day
            VStack(alignment: .leading, spacing: 6) {
                Text("This Day")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)

                Button(action: {
                    runExport(from: selectedDate, to: selectedDate, combine: true)
                }) {
                    HStack {
                        Image(systemName: format == .gpx ? "doc.text" : "doc.richtext")
                        Text("Share \(format.rawValue) of \(Self.dayDisplayFormatter.string(from: selectedDate))")
                            .fontWeight(.medium)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.accentColor.opacity(hasCurrentDayData ? 0.12 : 0.05))
                    .foregroundColor(hasCurrentDayData ? .accentColor : .secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .disabled(!hasCurrentDayData || isExporting)
            }

            Divider()

            // Option 2: Date Range
            VStack(alignment: .leading, spacing: 8) {
                Text("Range of Dates")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)

                HStack {
                    Text("From")
                        .font(.subheadline)
                    Spacer()
                    DatePicker(
                        "",
                        selection: $rangeStartDate,
                        in: minDate...maxDate,
                        displayedComponents: .date
                    )
                    .labelsHidden()
                    .onChange(of: rangeStartDate) { _, newStart in
                        if newStart > rangeEndDate {
                            rangeEndDate = newStart
                        }
                    }
                }

                HStack {
                    Text("To")
                        .font(.subheadline)
                    Spacer()
                    DatePicker(
                        "",
                        selection: $rangeEndDate,
                        in: rangeStartDate...maxDate,
                        displayedComponents: .date
                    )
                    .labelsHidden()
                }

                if format == .gpx {
                    Toggle("Combine in one GPX", isOn: $combineInOneGPX)
                        .font(.subheadline)
                } else {
                    Text("Generates a fitted PDF report with at least one page and map per day.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button(action: {
                    runExport(from: rangeStartDate, to: rangeEndDate, combine: combineInOneGPX)
                }) {
                    HStack {
                        Spacer()
                        Image(systemName: format == .gpx ? "square.and.arrow.up" : "doc.richtext.fill")
                        Text("Share Date Range (\(format.rawValue))")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                    .padding(.vertical, 10)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .disabled(isExporting)
            }

            Divider()

            // Anonymize toggle (applies to both one-day and multi-day GPX & PDF)
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $anonymizeData) {
                    Label("Anonymize data", systemImage: "eye.slash")
                        .font(.subheadline.weight(.medium))
                }
                Text("Strips place & group names, converts times to UTC, and shifts all coordinates by a random global vector.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 315)
        .presentationCompactAdaptation(.popover)
    }

    private func runExport(from start: Date, to end: Date, combine: Bool) {
        guard !isExporting else { return }
        isExporting = true
        errorMessage = nil

        let chosenFormat = format
        let shouldAnonymize = anonymizeData

        Task {
            do {
                let urls: [URL]
                switch chosenFormat {
                case .gpx:
                    urls = try await Task.detached(priority: .userInitiated) {
                        try ShareExportService.shared.exportGPX(
                            from: start,
                            to: end,
                            combineInOneGPX: combine,
                            anonymize: shouldAnonymize
                        )
                    }.value
                case .pdf:
                    let pdfURL = try await ShareExportService.shared.exportPDF(
                        from: start,
                        to: end,
                        anonymize: shouldAnonymize
                    )
                    urls = [pdfURL]
                }

                await MainActor.run {
                    isExporting = false
                    onExportCompleted(urls)
                }
            } catch {
                await MainActor.run {
                    isExporting = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Manage Places Share Popover (Top-Left Button)

struct SharePlacesPopoverView: View {
    let totalPlacesCount: Int
    let selectedPlace: Place?
    let onShareAll: (_ anonymize: Bool) -> Void
    let onShareSelected: (_ place: Place, _ anonymize: Bool) -> Void

    @State private var anonymizeData: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Share Places", systemImage: "square.and.arrow.up")
                .font(.headline)

            Button(action: {
                onShareAll(anonymizeData)
            }) {
                HStack {
                    Image(systemName: "mappin.and.ellipse")
                    Text("Share all places (\(totalPlacesCount))")
                        .fontWeight(.medium)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.accentColor.opacity(totalPlacesCount > 0 ? 0.12 : 0.05))
                .foregroundColor(totalPlacesCount > 0 ? .accentColor : .secondary)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .disabled(totalPlacesCount == 0)

            if let selectedPlace {
                Button(action: {
                    onShareSelected(selectedPlace, anonymizeData)
                }) {
                    HStack {
                        Image(systemName: "mappin.circle.fill")
                        Text("Share \"\(selectedPlace.name)\"")
                            .fontWeight(.medium)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.indigo.opacity(0.12))
                    .foregroundColor(.indigo)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $anonymizeData) {
                    Label("Anonymize data", systemImage: "eye.slash")
                        .font(.subheadline.weight(.medium))
                }
                Text("Strips place names, addresses & IDs, sets UTC, and shifts coordinates by a random global vector.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Exported JSON files can be imported directly from Options → Data management → Import data → Import places.")
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 295)
        .presentationCompactAdaptation(.popover)
    }
}
