import FluoresceinKit
import Propofol
import SwiftUI

/// Fluorescein's palette on Propofol's shared tokens. The accent is the dye's own green,
/// which marks a reading within its limit; orange marks one past it.
extension Theme {
    /// The dye green. Backed by the AccentColor asset, darker in light mode so it holds
    /// contrast on a pale card.
    static let dye = Color.accentColor
    /// A reading past its limit, or a raised system state.
    static let warn = Color.orange
    /// A critical system state.
    static let critical = Color.red
}

extension ThermalState {
    var tint: Color {
        switch self {
        case .nominal, .fair: Theme.dye
        case .serious: Theme.warn
        case .critical: Theme.critical
        }
    }
}

extension MemoryPressure {
    var tint: Color {
        switch self {
        case .normal: Theme.dye
        case .warning: Theme.warn
        case .critical: Theme.critical
        }
    }
}

extension Finding.Severity {
    var tint: Color {
        switch self {
        case .notice: Theme.dye
        case .warning: Theme.warn
        case .critical: Theme.critical
        }
    }
}
