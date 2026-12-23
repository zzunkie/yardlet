struct LiveProcessTable: ProcessTableReading {
    func entries() -> [ProcessTableEntry] { [] }
    func usage(of processID: Int32) -> ProcessUsageReading? { nil }
}
