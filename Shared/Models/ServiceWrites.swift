import Foundation

/// The per-service setting that decides whether clients can use a service's tools that change things.
///
/// A tool changes things unless it says that it only reads (`readOnlyHint` is `true`),
/// which is how MCP reads an annotation that is missing.
/// Each service that has such tools gets one "Allow tools that make changes" setting in iMCP's Settings.
/// Deleting is a write, so the same setting covers it.
/// While the setting is off, the service's write tools aren't listed to clients and calls to them are refused.
/// The per-tool switches in Settings apply on top of it.
enum ServiceWrites {
    /// The `UserDefaults` key of a service's setting.
    static func settingKey(forService serviceID: String) -> String {
        "writesEnabled.\(serviceID)"
    }

    /// Whether a service's write tools are on, using `defaultValue` until the person chooses.
    static func isEnabled(
        serviceID: String,
        defaultValue: Bool,
        defaults: UserDefaults = .standard
    ) -> Bool {
        defaults.object(forKey: settingKey(forService: serviceID)) as? Bool ?? defaultValue
    }

    static func setEnabled(
        _ isEnabled: Bool,
        serviceID: String,
        defaults: UserDefaults = .standard
    ) {
        defaults.set(isEnabled, forKey: settingKey(forService: serviceID))
    }

    /// For a service whose write tools became off by default: on an install that has the service on (`usageKey` is
    /// true) and never changed the setting, stores the earlier default, so the change doesn't take tools away.
    /// Runs once per service. New installs get the new default, and so do ones that have the service off.
    static func keepEarlierDefault(
        _ earlierDefault: Bool,
        serviceID: String,
        ifOn usageKey: String,
        defaults: UserDefaults = .standard
    ) {
        let doneKey = "writesDefaultSettled.\(serviceID)"
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)
        if defaults.object(forKey: settingKey(forService: serviceID)) == nil, defaults.bool(forKey: usageKey) {
            setEnabled(earlierDefault, serviceID: serviceID, defaults: defaults)
        }
    }
}

extension Tool {
    /// Whether the tool can change anything, rather than only read.
    var isWrite: Bool { annotations.readOnlyHint != true }
}

extension Service {
    /// The name that identifies the service in settings.
    var serviceID: String { String(describing: type(of: self)) }

    /// The tools of the service that change things.
    var writeToolNames: Set<String> {
        Set(tools.filter(\.isWrite).map(\.name))
    }

    /// Whether the service has a write tool, and so has an "Allow tools that make changes" setting.
    var hasWriteTools: Bool {
        tools.contains(where: \.isWrite)
    }

    func areWritesEnabled(defaults: UserDefaults = .standard) -> Bool {
        ServiceWrites.isEnabled(
            serviceID: serviceID,
            defaultValue: writesEnabledByDefault,
            defaults: defaults
        )
    }

    /// The tools that clients are offered: all of them,
    /// or only those that read while "Allow tools that make changes" is off.
    func listedTools(defaults: UserDefaults = .standard) -> [Tool] {
        let all = tools
        if areWritesEnabled(defaults: defaults) { return all }
        return all.filter { !$0.isWrite }
    }

    func isToolListed(_ name: String, defaults: UserDefaults = .standard) -> Bool {
        listedTools(defaults: defaults).contains { $0.name == name }
    }
}

/// How a service's Settings pane arranges its tools.
///
/// The tools that only read are in a section of their own.
/// The write tools are in a section after it, whose header holds the service's
/// "Allow tools that make changes" switch, because they depend on that switch.
/// A pane shows a section only when it has tools.
struct ServiceToolSections {
    let readTools: [Tool]
    let writeTools: [Tool]

    init(tools: [Tool]) {
        readTools = tools.filter { !$0.isWrite }
        writeTools = tools.filter(\.isWrite)
    }

    /// The header of the read tools' section:
    /// "Read-Only Tools" beside a section of write tools, and "Tools" when they are all the tools.
    var readToolsHeader: String {
        writeTools.isEmpty ? "Tools" : "Read-Only Tools"
    }
}

/// What a switch in a service's Settings pane shows.
///
/// While a switch that it depends on is off, the row is dimmed and can't be changed.
/// While "Allow tools that make changes" is off, a write tool's row shows no switch, whether the service is on or off,
/// because the dimmed row alone says that the tool is off.
/// Every other row shows its switch in its stored state, also while the service is off.
/// The stored setting never changes with the switches that it depends on.
/// Clients are offered a tool exactly when its row is enabled and its switch is on.
struct ToolSwitchState: Equatable {
    /// Whether the switch is on: the stored setting.
    var isOn: Bool
    /// Whether the person can change the switch; a row that can't be changed is dimmed.
    var isEnabled: Bool
    /// Whether the row shows its switch.
    var showsSwitch = true

    /// Whether clients can use what the switch controls.
    var isAvailable: Bool { isEnabled && isOn }

    /// The state of a service's "Allow tools that make changes" switch, which depends on the service's switch.
    static func allowWrites(isServiceOn: Bool, areWritesEnabled: Bool) -> Self {
        Self(isOn: areWritesEnabled, isEnabled: isServiceOn)
    }

    /// The state of a tool's switch, which depends on the service's switch
    /// and, for a write tool, on the "Allow tools that make changes" switch.
    static func tool(
        isWrite: Bool,
        isToolEnabled: Bool,
        isServiceOn: Bool,
        areWritesEnabled: Bool
    ) -> Self {
        let areWritesAllowed = !isWrite || areWritesEnabled
        return Self(
            isOn: isToolEnabled,
            isEnabled: isServiceOn && areWritesAllowed,
            showsSwitch: areWritesAllowed
        )
    }
}

/// A write tool was called while its service's "Allow tools that make changes" setting is off.
struct WritesDisabledError: ToolRefusalError, CustomStringConvertible, Equatable {
    let tool: String

    var refusal: ToolRefusal? { .writesDisabled }

    var description: String {
        "\(tool) changes things, and \"Allow tools that make changes\" is off for its service in iMCP's settings. Nothing was changed. Ask the person to turn it on in the service's settings if they want this."
    }

    var errorDescription: String? { description }
}
