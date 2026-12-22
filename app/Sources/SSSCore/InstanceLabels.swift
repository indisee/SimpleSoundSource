import Foundation

/// How to tell instances of a program apart by their command line.
public struct InstanceLabelRule: Equatable, Sendable {
    public let bundleIDPrefix: String
    /// Matched case-insensitively; its value is the next argument, unless that starts with "-".
    public let argument: String

    public init(bundleIDPrefix: String, argument: String) {
        self.bundleIDPrefix = bundleIDPrefix
        self.argument = argument
    }
}

public let builtInLabelRules: [InstanceLabelRule] = [
    InstanceLabelRule(bundleIDPrefix: "com.unity3d.UnityEditor", argument: "-projectPath")
]

/// `value` is the argument's value as given; `label` is its last path component.
public func instanceDetail(bundleID: String, arguments: [String], rules: [InstanceLabelRule])
    -> (value: String, label: String)?
{
    for rule in rules where bundleID.hasPrefix(rule.bundleIDPrefix) {
        guard
            let index = arguments.firstIndex(where: { $0.caseInsensitiveCompare(rule.argument) == .orderedSame }),
            index + 1 < arguments.count
        else { continue }
        let value = arguments[index + 1]
        guard !value.hasPrefix("-") else { continue }
        let label = (value as NSString).lastPathComponent
        guard !label.isEmpty, label != "/" else { continue }
        return (value, label)
    }
    return nil
}
