import Foundation

actor MockDeviceManager: DeviceManaging {
    private var storedDevices = SampleData.devices

    func devices() async -> [Device] { storedDevices }
    func device(id: UUID) async -> Device? { storedDevices.first { $0.id == id } }

    func update(_ device: Device) async {
        guard let index = storedDevices.firstIndex(where: { $0.id == device.id }) else { return }
        storedDevices[index] = device
    }
}
