import BambooCore
import Testing
@testable import BambooKit

private let row = FakeMaria.people.rows[0]

/// A table of 1,200 rows: two full pages and one of 200.
@MainActor private func paged() async -> (FakeMaria, TabSession) {
    let fake = FakeMaria()
    fake.tableSize.withLock { $0 = 1200 }
    let session = await connectedSession(fake)
    await session.select(table: "people")
    return (fake, session)
}

private func offsets(_ fake: FakeMaria) -> [Int] { fake.log.withLock { $0.browses.map(\.offset) } }

@Test @MainActor func pagesReplaceRowsInsteadOfPilingUp() async {
    let (fake, session) = await paged()
    #expect(session.page == 0 && session.hasNextPage)
    await session.go(toPage: 1)
    #expect(session.page == 1 && session.content?.rows.count == 500)
    await session.go(toPage: 2)
    #expect(session.content?.rows.count == 200 && !session.hasNextPage)
    await session.go(toPage: -1)
    #expect(session.page == 0)
    #expect(offsets(fake) == [0, 500, 1000, 0])
}

@Test @MainActor func lastPageCountsFirst() async {
    let (fake, session) = await paged()
    #expect(session.exactRows == nil)
    await session.goToLastPage()
    #expect(session.page == 2 && session.exactRows == 1200 && session.pageCount == 3)
    #expect(offsets(fake).last == 1000)
}

@Test @MainActor func pageCountUsesTheServerEstimateOnlyWithoutAFilter() async {
    let (_, session) = await paged()
    // The fake's table list says about 2 rows, fewer than are on screen.
    #expect(session.estimatedRows == 2 && session.pageCount == nil)
    session.filter = "id > 0"
    await session.reloadContent()
    #expect(session.estimatedRows == nil)
}

@Test @MainActor func sortingAndFilteringGoBackToTheFirstPage() async {
    let (_, session) = await paged()
    await session.goToLastPage()
    await session.sort(by: "name")
    #expect(session.page == 0 && session.exactRows == 1200)
    await session.go(toPage: 1)
    session.filter = "id > 0"
    await session.reloadContent()
    #expect(session.page == 0 && session.exactRows == nil)
}

@Test @MainActor func writingReloadsTheSamePageAndForgetsTheCount() async {
    let (fake, session) = await paged()
    await session.goToLastPage()
    let shape = TableShape(database: "shop", table: "people", columns: ["id", "name"], key: [0], editable: [true, true])
    session.delete(rows: [.existing(row)], in: shape, confirmed: 2)
    await session.flush()
    #expect(session.page == 2 && offsets(fake).last == 1000)
    #expect(session.exactRows == nil)
}

@Test @MainActor func deletingTheOnlyRowsOfTheLastPageStepsBack() async {
    let (fake, session) = await paged()
    await session.go(toPage: 2)
    let shape = TableShape(database: "shop", table: "people", columns: ["id", "name"], key: [0], editable: [true, true])
    fake.tableSize.withLock { $0 = 1000 }
    session.delete(rows: [.existing(row)], in: shape, confirmed: 2)
    await session.flush()
    #expect(session.page == 1 && session.content?.rows.count == 500)
}

@Test @MainActor func aPageFarPastTheEndGoesStraightToTheLast() async {
    let (fake, session) = await paged()
    await session.go(toPage: 999_999)
    #expect(session.page == 2 && session.content?.rows.count == 200)
    #expect(offsets(fake) == [0, 499_999_500, 1000])
}
