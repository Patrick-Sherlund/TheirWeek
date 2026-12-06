import SwiftUI

struct CalendarWeekPagingActions {
    let turn: CalendarPageTurn<CalendarWeek>?
    let move: (Int) -> Void
    let cancel: () -> Void
}

/// Owns the turn above the scrolling agenda so a new week's scroll identity
/// does not tear down the page halfway through a fold.
struct CalendarWeekPager<Content: View>: View {
    typealias Turn = CalendarPageTurn<CalendarWeek>

    let date: Date
    let day: FamilyDay
    let project: (Date) -> CalendarWeek
    let navigate: (Date) -> Void
    @ViewBuilder var content: (CalendarWeek, CalendarWeekPagingActions) -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var turn: Turn?
    @State private var requestedDate: Date?

    var body: some View {
        let week = displayedWeek
        let actions = CalendarWeekPagingActions(turn: reduceMotion ? nil : turn,
                                                move: { page(by: $0, from: week) }, cancel: cancel)
        content(week, actions)
            .task(id: turn?.id) { await playTurn() }
            .onChange(of: date) {
                if let landing = turn?.landing.selection, !day.calendar.isDate(landing, inSameDayAs: date) {
                    cancel()
                }
            }
            .onChange(of: reduceMotion) { if reduceMotion { settle() } }
            .onChange(of: scenePhase) { if scenePhase != .active { settle() } }
            .onDisappear(perform: cancel)
    }

    private var displayedWeek: CalendarWeek {
        if let landing = turn?.landing, let selection = landing.selection,
           day.calendar.isDate(selection, inSameDayAs: date) {
            return landing.content
        }
        return project(date)
    }

    private func page(by offset: Int, from week: CalendarWeek) {
        let target = day.adding(offset * 7, to: requestedDate ?? date)
        guard abs(offset) == 1, !reduceMotion, scenePhase == .active else {
            cancel()
            navigate(target)
            return
        }
        requestedDate = target
        if let current = turn, let landing = current.landing.selection {
            // An opposite tap first cancels any queued weeks. If it crosses
            // this fold, retrace the same geometry immediately.
            if current.towardLater ? target < landing : target > landing {
                let reversed = Turn(reversing: current)
                turn = reversed
                if let selection = reversed.landing.selection { navigate(selection) }
            }
        } else {
            begin(from: .init(start: week.start, content: week, selection: date), to: target)
        }
    }

    private func begin(from source: Turn.Page, to target: Date) {
        let next = project(target)
        turn = Turn(from: source, to: .init(start: next.start, content: next, selection: target))
        navigate(target)
    }

    private func playTurn() async {
        guard !Task.isCancelled, var current = turn else { return }
        current.start()
        turn = current
        do { try await Task.sleep(for: .seconds(current.duration)) } catch { return }
        guard turn?.id == current.id else { return }
        guard let target = requestedDate, let landing = current.landing.selection,
              !day.calendar.isDate(landing, inSameDayAs: target) else {
            cancel()
            return
        }
        // Every fold is between neighbors, even after a burst of input.
        begin(from: current.landing, to: day.adding(target > landing ? 7 : -7, to: landing))
    }

    private func cancel() {
        requestedDate = nil
        turn = nil
    }

    private func settle() {
        let target = requestedDate
        cancel()
        if let target { navigate(target) }
    }
}
