import Foundation
import onnxruntime

/// The part of ONNX Runtime's C API that Supertonic needs. The runtime is the one
/// sherpa-onnx links (onnxruntime-libs 1.28.2), which already runs next to LiteRT-LM.
enum ORT {
    static let api: OrtApi = {
        guard let base = OrtGetApiBase(), let api = base.pointee.GetApi!(UInt32(ORT_API_VERSION)) else {
            fatalError("This ONNX Runtime has no API version \(ORT_API_VERSION)")
        }
        return api.pointee
    }()

    // These two are made once and then only read, and ONNX Runtime allows that from any thread.

    /// The process's one environment. ONNX Runtime shares a single one anyway.
    nonisolated(unsafe) static let environment: OpaquePointer = {
        var environment: OpaquePointer?
        do {
            try check(api.CreateEnv!(ORT_LOGGING_LEVEL_WARNING, "supertonic", &environment))
        } catch {
            fatalError("ONNX Runtime couldn't start: \(error)")
        }
        return environment!
    }()

    /// Where input tensors live: CPU memory that the caller owns.
    nonisolated(unsafe) static let memoryInfo: OpaquePointer = {
        var info: OpaquePointer?
        do {
            try check(api.CreateCpuMemoryInfo!(OrtDeviceAllocator, OrtMemTypeDefault, &info))
        } catch {
            fatalError("ONNX Runtime couldn't describe CPU memory: \(error)")
        }
        return info!
    }()

    /// Throws a failed call's message, and frees its status.
    static func check(_ status: OpaquePointer?) throws {
        guard let status else { return }
        let message = api.GetErrorMessage!(status).map { String(cString: $0) } ?? "unknown error"
        api.ReleaseStatus!(status)
        throw SupertonicError.runtime(message)
    }
}

/// One loaded model.
final class ORTSession {
    private let session: OpaquePointer

    init(model: URL, threads: Int) throws {
        var options: OpaquePointer?
        try ORT.check(ORT.api.CreateSessionOptions!(&options))
        defer { ORT.api.ReleaseSessionOptions!(options) }
        try ORT.check(ORT.api.SetIntraOpNumThreads!(options, Int32(threads)))
        try ORT.check(ORT.api.SetSessionGraphOptimizationLevel!(options, ORT_ENABLE_ALL))
        var session: OpaquePointer?
        try ORT.check(ORT.api.CreateSession!(ORT.environment, model.path, options, &session))
        self.session = session!
    }

    deinit {
        ORT.api.ReleaseSession!(session)
    }

    /// Runs the model and returns its output `output`, which must be Float32.
    func run(_ inputs: KeyValuePairs<String, ORTTensor>, output: String) throws -> ORTOutput {
        let names = inputs.map { strdup($0.key) }
        let outputName = strdup(output)
        defer {
            names.forEach { free($0) }
            free(outputName)
        }
        let inputNames = names.map { UnsafePointer($0) }
        let values: [OpaquePointer?] = inputs.map { $0.value.value }
        let outputNames = [UnsafePointer(outputName)]
        var result: OpaquePointer?
        try ORT.check(ORT.api.Run!(session, nil, inputNames, values, values.count, outputNames, 1, &result))
        defer { ORT.api.ReleaseValue!(result) }

        var info: OpaquePointer?
        try ORT.check(ORT.api.GetTensorTypeAndShape!(result, &info))
        defer { ORT.api.ReleaseTensorTypeAndShapeInfo!(info) }
        var rank = 0
        try ORT.check(ORT.api.GetDimensionsCount!(info, &rank))
        var shape = [Int64](repeating: 0, count: rank)
        try ORT.check(ORT.api.GetDimensions!(info, &shape, rank))
        var count = 0
        try ORT.check(ORT.api.GetTensorShapeElementCount!(info, &count))
        var data: UnsafeMutableRawPointer?
        try ORT.check(ORT.api.GetTensorMutableData!(result, &data))
        guard let data else { throw SupertonicError.runtime("\(output) has no data") }
        let floats = data.bindMemory(to: Float.self, capacity: count)
        return ORTOutput(values: Array(UnsafeBufferPointer(start: floats, count: count)), shape: shape.map(Int.init))
    }
}

/// A model's output, copied out of the runtime.
struct ORTOutput {
    let values: [Float]
    let shape: [Int]
}

/// An input tensor. It keeps its own copy of the data, which the runtime reads in place.
final class ORTTensor {
    let value: OpaquePointer
    private let data: UnsafeMutableRawPointer

    convenience init(_ values: [Float], shape: [Int]) throws {
        try self.init(values, shape: shape, type: ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT)
    }

    convenience init(_ values: [Int64], shape: [Int]) throws {
        try self.init(values, shape: shape, type: ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64)
    }

    private init<Element>(_ values: [Element], shape: [Int], type: ONNXTensorElementDataType) throws {
        precondition(shape.reduce(1, *) == values.count, "\(values.count) values don't fill the shape \(shape)")
        let byteCount = values.count * MemoryLayout<Element>.stride
        let data = UnsafeMutableRawPointer.allocate(byteCount: max(byteCount, 1), alignment: 64)
        values.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress { data.copyMemory(from: base, byteCount: byteCount) }
        }
        let dimensions = shape.map(Int64.init)
        var value: OpaquePointer?
        do {
            try ORT.check(ORT.api.CreateTensorWithDataAsOrtValue!(
                ORT.memoryInfo, data, byteCount, dimensions, dimensions.count, type, &value
            ))
        } catch {
            data.deallocate()
            throw error
        }
        self.value = value!
        self.data = data
    }

    deinit {
        ORT.api.ReleaseValue!(value)
        data.deallocate()
    }
}
