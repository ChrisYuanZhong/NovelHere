import SwiftUI

/// Runs `body` in a transaction with every animation off, explicit and implicit.
@MainActor
func withoutAnimation(_ body: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, body)
}
