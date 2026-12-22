import SSSCore
import Testing

@Test func instanceDetailFollowsRules() {
    let rules = [InstanceLabelRule(bundleIDPrefix: "com.example.editor", argument: "-project")]
    func label(_ id: String, _ args: [String]) -> String? { instanceDetail(bundleID: id, arguments: args, rules: rules)?.label }
    #expect(label("com.example.editor", ["ed", "-project", "/p/MyProject"]) == "MyProject")
    #expect(label("com.example.editor.beta", ["ed", "-PROJECT", "/p/My Project/"]) == "My Project")
    #expect(label("com.example.editor", ["ed", "-batch"]) == nil)
    #expect(label("com.example.editor", ["ed", "-project"]) == nil)
    #expect(label("com.other", ["x", "-project", "/p/MyProject"]) == nil)
    #expect(instanceDetail(bundleID: "com.example.editor", arguments: ["ed", "-project", "/p/A/"], rules: rules)?.value == "/p/A/")
}

@Test func valueWithoutAUsableNameGivesNoDetail() {
    let rules = [InstanceLabelRule(bundleIDPrefix: "com.example.editor", argument: "-project")]
    #expect(instanceDetail(bundleID: "com.example.editor", arguments: ["ed", "-project", ""], rules: rules)?.label == nil)
    #expect(instanceDetail(bundleID: "com.example.editor", arguments: ["ed", "-project", "/"], rules: rules)?.label == nil)
    #expect(instanceDetail(bundleID: "com.example.editor", arguments: [], rules: rules)?.label == nil)
}

@Test func aFollowingFlagIsNotTheValue() {
    let rules = [InstanceLabelRule(bundleIDPrefix: "com.example.editor", argument: "-project")]
    #expect(instanceDetail(bundleID: "com.example.editor", arguments: ["ed", "-project", "-batch"], rules: rules)?.value == nil)
}

@Test func builtInRulesCoverTheUnityEditor() {
    let detail = instanceDetail(
        bundleID: "com.unity3d.UnityEditor5.x",
        arguments: ["Unity", "-projectpath", "/p/MyProject"],
        rules: builtInLabelRules
    )
    #expect(detail?.value == "/p/MyProject")
    #expect(detail?.label == "MyProject")
}
