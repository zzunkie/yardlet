import Foundation
@_spi(WinRTInternal) @preconcurrency import UWP
@_spi(WinRTInternal) @preconcurrency import WindowsFoundation
import WinSDK

enum WindowsHelloWindow {
    static let manager: StaticString = "Windows.Security.Credentials.KeyCredentialManager"

    static func creation(of name: String, over window: UInt) -> Creation? {
        let creator: Creator? = try? RoGetActivationFactory(manager)
        return (try? creator?.create(name, over: window)).map(Creation.init)
    }

    static func signature(of data: UWP.Buffer, by credential: UWP.KeyCredential, over window: UInt) -> Signature? {
        let signer: Signer? = try? credential.thisPtr.QueryInterface()
        return (try? signer?.sign(data, over: window)).map(Signature.init)
    }

    static func wait(for operation: WindowsFoundation.IInspectable,
                     _ follow: (@escaping @Sendable () -> Void) throws -> Void) async {
        nonisolated(unsafe) let operation = operation
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                do { try follow { continuation.resume() } } catch { continuation.resume() }
            }
        } onCancel: {
            let running: __ABI_Windows_Foundation.IAsyncInfo? = try? operation.QueryInterface()
            try? running?.Cancel()
        }
    }

    struct Creation: @unchecked Sendable {
        let operation: UWP.IAsyncOperationKeyCredentialRetrievalResult

        func result() async throws -> UWP.KeyCredentialRetrievalResult? {
            await WindowsHelloWindow.wait(for: operation) { done in try operation.put_Completed { _, _ in done() } }
            return try operation.GetResults()
        }
    }

    struct Signature: @unchecked Sendable {
        let operation: UWP.IAsyncOperationKeyCredentialOperationResult

        func result() async throws -> UWP.KeyCredentialOperationResult? {
            await WindowsHelloWindow.wait(for: operation) { done in try operation.put_Completed { _, _ in done() } }
            return try operation.GetResults()
        }
    }

    final class Creator: WindowsFoundation.IInspectable {
        private typealias Create = @convention(c) (UnsafeMutableRawPointer, UInt64, UnsafeMutableRawPointer?, Int32,
                                                   UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32

        override class var IID: WindowsFoundation.IID {
            WindowsFoundation.IID(Data1: 0x30B1_B9C9, Data2: 0x61EF, Data3: 0x43E8,
                                  Data4: (0x88, 0xAC, 0xCC, 0x43, 0x3B, 0x38, 0xD1, 0xA6))
        }

        func create(_ name: String, over window: UInt) throws -> UWP.IAsyncOperationKeyCredentialRetrievalResult {
            let name = try HString(name), create = firstMethod(as: Create.self)
            return UWP.IAsyncOperationKeyCredentialRetrievalResult(try answer { operation in
                withExtendedLifetime(name) {
                    create.call(create.this, UInt64(window), UnsafeMutableRawPointer(name.get()),
                                Int32(UWP.KeyCredentialCreationOption.replaceExisting.rawValue), &operation)
                }
            })
        }
    }

    final class Signer: WindowsFoundation.IInspectable {
        private typealias Sign = @convention(c) (UnsafeMutableRawPointer, UInt64, UnsafeMutableRawPointer?,
                                                 UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32

        override class var IID: WindowsFoundation.IID {
            WindowsFoundation.IID(Data1: 0x050D_EB3B, Data2: 0xB19C, Data3: 0x4635,
                                  Data4: (0x9D, 0xF6, 0x56, 0x50, 0xD6, 0x6C, 0x62, 0xB1))
        }

        func sign(_ data: UWP.Buffer, over window: UInt) throws -> UWP.IAsyncOperationKeyCredentialOperationResult {
            let sign = firstMethod(as: Sign.self)
            let bytes: __ABI_Windows_Storage_Streams.IBuffer = try data.thisPtr.QueryInterface()
            return UWP.IAsyncOperationKeyCredentialOperationResult(try answer { operation in
                withExtendedLifetime(bytes) {
                    sign.call(sign.this, UInt64(window), UnsafeMutableRawPointer(bytes.pUnk.borrow), &operation)
                }
            })
        }
    }
}

extension WindowsFoundation.IInspectable {
    func firstMethod<Method>(as type: Method.Type) -> (this: UnsafeMutableRawPointer, call: Method) {
        let this = UnsafeMutableRawPointer(pUnk.borrow), place = 6 * MemoryLayout<UnsafeRawPointer>.stride
        return (this, this.load(as: UnsafeRawPointer.self).load(fromByteOffset: place, as: type))
    }

    func answer(_ ask: (inout UnsafeMutableRawPointer?) -> Int32) throws -> ComPtr<C_IInspectable> {
        let operation = try ComPtrs.initialize(to: C_IInspectable.self) { try CHECKED(ask(&$0)) }
        guard let operation else { throw WindowsFoundation.Error(hr: E_FAIL) }
        return operation
    }
}
