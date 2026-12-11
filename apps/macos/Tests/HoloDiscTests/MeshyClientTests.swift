import Foundation
import Testing
@testable import HoloDiscCore

@Suite("Meshy 3D generation (mocked — zero live API calls)")
struct MeshyClientTests {
    @Test func textAndImagePayloadEncoding() throws {
        let preview = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            MeshyTextTo3DRequest.preview(prompt: "chrome koi sculpture", modelType: .smartTopology))) as! [String: Any]
        #expect(preview["mode"] as? String == "preview")
        #expect(preview["prompt"] as? String == "chrome koi sculpture")
        #expect(preview["model_type"] as? String == "smart-topology")
        #expect(preview["target_formats"] as? [String] == ["obj", "usdz", "glb"])
        #expect(preview["preview_task_id"] == nil && preview["enable_pbr"] == nil)

        let refine = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            MeshyTextTo3DRequest.refine(previewTaskID: "task-1"))) as! [String: Any]
        #expect(refine["mode"] as? String == "refine")
        #expect(refine["preview_task_id"] as? String == "task-1")
        #expect(refine["enable_pbr"] as? Bool == true)
        #expect(refine["prompt"] == nil)

        let uri = MeshyImageTo3DRequest.dataURI(Data([0x89, 0x50, 0x4E, 0x47]), pathExtension: "PNG")
        #expect(uri == "data:image/png;base64,iVBORw==")
        #expect(MeshyImageTo3DRequest.dataURI(Data([1]), pathExtension: "jpg").hasPrefix("data:image/jpeg;base64,"))
        let image = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            MeshyImageTo3DRequest(imageURL: uri, targetFormats: MeshyClient.targetFormats))) as! [String: Any]
        #expect(image["image_url"] as? String == uri)
        #expect(image["target_formats"] as? [String] == ["obj", "usdz", "glb"])
    }

    @Test func taskDecodingPrefersOBJThenUSDZ() throws {
        let json = #"{"id":"t1","status":"SUCCEEDED","progress":100,"thumbnail_url":"https://assets.meshy.ai/t.png","model_urls":{"glb":"https://assets.meshy.ai/m.glb","usdz":"https://assets.meshy.ai/m.usdz","obj":"https://assets.meshy.ai/m.obj","fbx":""}}"#
        let task = try JSONDecoder().decode(MeshyTask.self, from: Data(json.utf8))
        #expect(task.succeeded && task.isFinished && task.progress == 100)
        #expect(task.preferredModel?.format == "obj")
        #expect(task.modelURLs["fbx"] == nil)
        let usdzOnly = try JSONDecoder().decode(MeshyTask.self, from: Data(
            #"{"id":"t2","status":"SUCCEEDED","model_urls":{"usdz":"https://a/m.usdz","glb":"https://a/m.glb"}}"#.utf8))
        #expect(usdzOnly.preferredModel?.format == "usdz")
        let pending = try JSONDecoder().decode(MeshyTask.self, from: Data(#"{"id":"t3","status":"IN_PROGRESS","progress":40}"#.utf8))
        #expect(!pending.isFinished && pending.preferredModel == nil)
    }

    @Test func createPollAndDownloadWithMockedURLProtocol() async throws {
        let polls = Counter()
        let obj = "v 0 0 0\nv 1 0 0\nv 0 1 0\nv 0 0 1\nf 1 2 3\nf 1 2 4\nf 1 3 4\nf 2 3 4\n"
        let (session, id) = MockURLProtocol.session { request in
            let url = request.url!
            switch (request.httpMethod ?? "GET", url.host ?? "", url.path) {
            case ("POST", "api.meshy.ai", "/openapi/v2/text-to-3d"):
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
                return (202, Data(#"{"result":"task-42"}"#.utf8), [:])
            case ("GET", "api.meshy.ai", "/openapi/v2/text-to-3d/task-42"):
                let n = polls.increment()
                let body = n < 3
                    ? #"{"id":"task-42","status":"IN_PROGRESS","progress":\#(n * 30)}"#
                    : #"{"id":"task-42","status":"SUCCEEDED","progress":100,"thumbnail_url":"https://assets.meshy.ai/t.png","model_urls":{"obj":"https://assets.meshy.ai/task-42/model.obj","usdz":"https://assets.meshy.ai/task-42/model.usdz","glb":"https://assets.meshy.ai/task-42/model.glb"}}"#
                return (200, Data(body.utf8), [:])
            case ("GET", "assets.meshy.ai", "/task-42/model.obj"):
                return (200, Data(obj.utf8), [:])
            default:
                return (404, Data(#"{"message":"not mocked"}"#.utf8), [:])
            }
        }
        let client = MeshyClient(session: session, pollInterval: .milliseconds(1)) { "test-key" }
        let taskID = try await client.createTextTo3D(.preview(prompt: "koi"))
        #expect(taskID == "task-42")
        let progress = Counter()
        let task = try await client.waitForTask(.textTo3D, id: taskID) { _ in _ = progress.increment() }
        #expect(task.succeeded && progress.value == 3)
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "holodisc-v2-meshy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = try await client.downloadModel(task, into: dir)
        #expect(file.pathExtension == "obj")
        let mesh = try ModelImporter.load(file)
        #expect(mesh.triangleCount == 4)

        let sent = MockURLProtocol.requests(id)
        #expect(sent.filter { $0.httpMethod == "POST" }.count == 1)
        let body = try JSONSerialization.jsonObject(with: try #require(sent.first?.httpBody)) as! [String: Any]
        #expect(body["mode"] as? String == "preview")
        #expect(!sent.contains { $0.url?.host == "api.meshy.ai" && $0.url?.path.contains("image-to-3d") == true })
    }

    @Test func failedTaskAndHTTPErrorsSurface() async throws {
        let (session, _) = MockURLProtocol.session { request in
            if request.url!.path.hasSuffix("/bad") {
                return (200, Data(#"{"id":"bad","status":"FAILED","task_error":{"message":"prompt rejected"}}"#.utf8), [:])
            }
            return (401, Data(#"{"message":"Invalid API key"}"#.utf8), [:])
        }
        let client = MeshyClient(session: session, pollInterval: .milliseconds(1)) { "test-key" }
        await #expect(throws: MeshyError.failed("prompt rejected")) { try await client.waitForTask(.imageTo3D, id: "bad") }
        await #expect(throws: MeshyError.http(401, "Invalid API key")) {
            try await client.createImageTo3D(MeshyImageTo3DRequest(imageURL: "data:image/png;base64,AA==",
                                                                   targetFormats: MeshyClient.targetFormats))
        }
    }

    @Test func pollingCancelsCleanly() async throws {
        let (session, _) = MockURLProtocol.session { _ in
            (200, Data(#"{"id":"slow","status":"IN_PROGRESS","progress":5}"#.utf8), [:])
        }
        let client = MeshyClient(session: session, pollInterval: .milliseconds(20)) { "test-key" }
        let task = Task { try await client.waitForTask(.textTo3D, id: "slow") }
        try await Task.sleep(for: .milliseconds(60))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func credentialPriorityPrefersEnvironmentAndLocalStore() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appending(path: "holodisc-meshy-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let local = LocalSecretStore(fileURL: tmp)

        let envStore = MeshyCredentialStore(
            environment: ["MESHY_API_KEY": "  env-key  "],
            useLocalStore: true,
            secretStore: local
        )
        let resolved = try envStore.resolve()
        #expect(resolved.key == "env-key" && resolved.source == .environment)
        #expect(envStore.cachedSource == .environment)

        let none = MeshyCredentialStore(environment: [:], useLocalStore: false)
        #expect(throws: MeshyError.missingKey) { try none.resolve() }
        #expect(none.cachedSource == .missing)

        let savedStore = MeshyCredentialStore(environment: [:], useLocalStore: true, secretStore: local)
        try savedStore.save("  local-meshy-key\n")
        #expect(try savedStore.key() == "local-meshy-key")
        #expect(savedStore.cachedSource == .saved)

        let reloaded = MeshyCredentialStore(environment: [:], useLocalStore: true, secretStore: local)
        let reopened = try reloaded.resolve()
        #expect(reopened.key == "local-meshy-key" && reopened.source == .saved)

        savedStore.forget()
        #expect(savedStore.cachedSource == .missing)
        #expect(throws: MeshyError.missingKey) { try savedStore.resolve() }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func increment() -> Int { lock.withLock { n += 1; return n } }
}
