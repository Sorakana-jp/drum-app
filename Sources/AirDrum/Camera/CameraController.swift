import AVFoundation
import CoreVideo

protocol CameraControllerDelegate: AnyObject {
    func cameraController(_ controller: CameraController, didCapture pixelBuffer: CVPixelBuffer, timestamp: CFTimeInterval)
}

final class CameraController: NSObject {
    weak var delegate: CameraControllerDelegate?

    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "airdrum.camera.session")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let processingQueue = DispatchQueue(label: "airdrum.camera.frame", qos: .userInteractive)

    private(set) var currentPosition: AVCaptureDevice.Position = .front

    func requestAccessAndStart(position: AVCaptureDevice.Position = .front) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndStart(position: position)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard granted else { return }
                self?.configureAndStart(position: position)
            }
        default:
            break
        }
    }

    func switchCamera() {
        let newPosition: AVCaptureDevice.Position = currentPosition == .front ? .back : .front
        configureAndStart(position: newPosition)
    }

    private func configureAndStart(position: AVCaptureDevice.Position) {
        sessionQueue.async {
            self.session.beginConfiguration()
            self.session.sessionPreset = .high

            for input in self.session.inputs {
                self.session.removeInput(input)
            }
            for output in self.session.outputs {
                self.session.removeOutput(output)
            }

            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                return
            }
            self.session.addInput(input)

            self.videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            self.videoOutput.alwaysDiscardsLateVideoFrames = true
            self.videoOutput.setSampleBufferDelegate(self, queue: self.processingQueue)

            guard self.session.canAddOutput(self.videoOutput) else {
                self.session.commitConfiguration()
                return
            }
            self.session.addOutput(self.videoOutput)

            if let connection = self.videoOutput.connection(with: .video) {
                if connection.isVideoOrientationSupported {
                    connection.videoOrientation = .portrait
                }
                if connection.isVideoMirroringSupported {
                    connection.isVideoMirrored = (position == .front)
                }
            }

            self.currentPosition = position
            self.session.commitConfiguration()

            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let timestamp = CACurrentMediaTime()
        delegate?.cameraController(self, didCapture: pixelBuffer, timestamp: timestamp)
    }
}
