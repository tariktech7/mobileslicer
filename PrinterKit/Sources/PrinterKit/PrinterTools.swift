/// One hotend the printer can heat: a nozzle of a two-nozzle printer or a tool of a tool changer. There can be any number.
public struct PrinterTool: Equatable, Identifiable, Sendable {
    /// Number the printer uses. The same id goes into `PrinterSetting.nozzle(_:id:)`.
    public var id: Int
    /// Name from the printer's configuration, nil if it only has a number
    public var name: String?
    public var temperature = PrinterSnapshot.Temperature()
    public var diameter: Double?
    /// The tool that prints right now or sits in the carriage
    public var active: Bool

    public init(id: Int, name: String? = nil, temperature: PrinterSnapshot.Temperature = .init(), diameter: Double? = nil, active: Bool = false) {
        self.id = id
        self.name = name
        self.temperature = temperature
        self.diameter = diameter
        self.active = active
    }
}

/// A nozzle waiting in a magazine, like the six of the Bambu Lab H2C. It has no temperature of its own.
public struct PrinterRackNozzle: Equatable, Identifiable, Sendable {
    /// Place in the magazine, from 0
    public var id: Int
    public var diameter: Double?
    public var material: BambuState.Nozzle.Material?
    public var flow: BambuState.Nozzle.Flow?
    public var color: FilamentColor?

    public init(id: Int, diameter: Double? = nil, material: BambuState.Nozzle.Material? = nil, flow: BambuState.Nozzle.Flow? = nil, color: FilamentColor? = nil) {
        self.id = id
        self.diameter = diameter
        self.material = material
        self.flow = flow
        self.color = color
    }
}
