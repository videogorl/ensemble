import SwiftUI

struct KeyedMenu<Content: View, Label: View>: View {
    let key: [any Equatable]
    let content: () -> Content
    let label: () -> Label

    init(
        rebuildsOn key: [any Equatable],
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.key = key
        self.content = content
        self.label = label
    }

    var body: some View {
        KeyedMenuBody(key: MenuKey(values: key), content: content, label: label)
            .equatable()
    }
}

private struct KeyedMenuBody<Content: View, Label: View>: View, Equatable {
    let key: MenuKey
    let content: () -> Content
    let label: () -> Label

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key
    }

    var body: some View {
        Menu(content: content, label: label)
    }
}

private struct MenuKey: Equatable {
    let values: [any Equatable]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.values.count == rhs.values.count
            && zip(lhs.values, rhs.values).allSatisfy { $0.isEqual(to: $1) }
    }
}

extension Equatable {
    fileprivate func isEqual(to other: any Equatable) -> Bool {
        (other as? Self) == self
    }
}
