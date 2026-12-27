import AVFoundation

/// Xoá chấm trong đoạn phim của Live Photo, giữ nguyên tiếng và mã ghép với ảnh.
enum LiveFixer {
    private struct Pipe {
        let output: AVAssetReaderTrackOutput
        let input: AVAssetWriterInput
        let heals: Bool
    }

    /// Quá 12 giây thì bỏ phần Live, để ảnh vẫn được lưu.
    static func fixInTime(_ url: URL, flaws: Flaws, zoom: Double, look: Look = Look()) async -> URL? {
        await withCheckedContinuation { (done: CheckedContinuation<URL?, Never>) in
            let lock = NSLock()
            var open = true
            func finish(_ u: URL?) {
                let first = lock.withLock { () -> Bool in defer { open = false }; return open }
                if first { done.resume(returning: u) }
            }
            Task { finish(await fix(url, flaws: flaws, zoom: zoom, look: look)) }
            DispatchQueue.global().asyncAfter(deadline: .now() + 12) { finish(nil) }
        }
    }

    static func fix(_ url: URL, flaws: Flaws, zoom: Double, look: Look = Look()) async -> URL? {
        if flaws.isEmpty, look.filter == .none { return url }
        let asset = AVURLAsset(url: url)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        do {
            let tracks = try await asset.load(.tracks)
            let metadata = try await asset.load(.metadata)
            let reader = try AVAssetReader(asset: asset)
            let writer = try AVAssetWriter(outputURL: out, fileType: .mov)
            writer.metadata = metadata
            var pipes: [Pipe] = []
            for track in tracks {
                let formats = try await track.load(.formatDescriptions)
                let isVideo = track.mediaType == .video
                let output: AVAssetReaderTrackOutput
                let input: AVAssetWriterInput
                if isVideo {
                    let size = try await track.load(.naturalSize)
                    output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                    ])
                    input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                        AVVideoCodecKey: AVVideoCodecType.hevc,
                        AVVideoWidthKey: Int(size.width),
                        AVVideoHeightKey: Int(size.height)
                    ])
                    input.transform = try await track.load(.preferredTransform)
                } else {
                    output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                    input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: formats.first)
                }
                guard reader.canAdd(output), writer.canAdd(input) else { continue }
                reader.add(output)
                writer.add(input)
                pipes.append(Pipe(output: output, input: input, heals: isVideo))
            }
            guard reader.startReading(), writer.startWriting() else { return nil }
            writer.startSession(atSourceTime: .zero)

            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                let group = DispatchGroup()
                let memory = HealMemory(), styler = StyleRenderer()
                for (i, pipe) in pipes.enumerated() {
                    group.enter()
                    var finished = false
                    pipe.input.requestMediaDataWhenReady(on: DispatchQueue(label: "live.\(i)")) {
                        while !finished, pipe.input.isReadyForMoreMediaData {
                            guard var buffer = pipe.output.copyNextSampleBuffer() else {
                                finished = true
                                pipe.input.markAsFinished()
                                group.leave()
                                return
                            }
                            if pipe.heals, let pixels = CMSampleBufferGetImageBuffer(buffer) {
                                PixelAccess.heal(pixels, flaws: flaws, zoom: zoom, memory: memory)
                                buffer = styler.apply(buffer, style: look.filter, amount: look.amount ?? 1)
                            }
                            if !pipe.input.append(buffer) {
                                finished = true
                                pipe.input.markAsFinished()
                                group.leave()
                                return
                            }
                        }
                    }
                }
                group.notify(queue: .global()) { done.resume() }
            }
            guard reader.status == .completed else { writer.cancelWriting(); return nil }
            await writer.finishWriting()
            return writer.status == .completed ? out : nil
        } catch {
            return nil
        }
    }
}
