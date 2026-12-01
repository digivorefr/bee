import SwiftUI

extension Binding {
    /// The element of a list that has the identity of `element`, read and written by identity: a binding by index
    /// can outlive its row when one is removed mid-edit. Once the element is gone, it reads `element` and writes nothing.
    func element<Element: Identifiable>(_ element: Element) -> Binding<Element> where Value == [Element] {
        let id = element.id
        return Binding<Element>(
            get: { wrappedValue.first { $0.id == id } ?? element },
            set: { updated in
                if let index = wrappedValue.firstIndex(where: { $0.id == id }) { wrappedValue[index] = updated }
            }
        )
    }

    /// Whether the set holds `member`, as a switch: on inserts it, off removes it.
    func contains<Member: Hashable>(_ member: Member) -> Binding<Bool> where Value == Set<Member> {
        Binding<Bool>(
            get: { wrappedValue.contains(member) },
            set: { isIn in
                if isIn { wrappedValue.insert(member) } else { wrappedValue.remove(member) }
            }
        )
    }

    /// Whether the list holds `member`, as a switch: on appends it once, off removes it.
    func contains<Member: Equatable>(_ member: Member) -> Binding<Bool> where Value == [Member] {
        Binding<Bool>(
            get: { wrappedValue.contains(member) },
            set: { isIn in
                if isIn {
                    if !wrappedValue.contains(member) { wrappedValue.append(member) }
                } else {
                    wrappedValue.removeAll { $0 == member }
                }
            }
        )
    }
}
