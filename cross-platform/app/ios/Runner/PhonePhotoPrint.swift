import Flutter
import ImageIO
import Photos
import PhotosUI
import UIKit
import UniformTypeIdentifiers

@MainActor
final class PhonePhotoPrint: NSObject, PHPickerViewControllerDelegate,
  UIAdaptivePresentationControllerDelegate, UIPrintInteractionControllerDelegate {
  private let registrar: FlutterPluginRegistrar
  private let channel: FlutterMethodChannel
  private var active: (id: UUID, reply: FlutterResult)?
  private weak var photoPicker: PHPickerViewController?
  private var requestedPaper: PhotoPrintPaper = .a4

  init(registrar: FlutterPluginRegistrar) {
    self.registrar = registrar
    channel = FlutterMethodChannel(name: "cc.huevia/photo-print", binaryMessenger: registrar.messenger())
    super.init()
    channel.setMethodCallHandler { [weak self] call, reply in
      DispatchQueue.main.async {
        guard let self = self else {
          reply(FlutterError(code: "PRINT_UNAVAILABLE", message: "暂时无法打开打印。", details: nil))
          return
        }
        self.handle(call, reply: reply)
      }
    }
  }

  private var presenter: UIViewController? {
    guard let controller = registrar.viewController,
          let scene = controller.viewIfLoaded?.window?.windowScene,
          scene.activationState == .foregroundActive,
          controller.presentedViewController == nil else { return nil }
    return controller
  }

  private func handle(_ call: FlutterMethodCall, reply: @escaping FlutterResult) {
    guard ["pickPhotos", "preparePhotos", "printPhotos"].contains(call.method) else {
      reply(FlutterMethodNotImplemented)
      return
    }
    guard active == nil else {
      reply(FlutterError(code: "PRINT_BUSY", message: "请先关闭当前的照片选择或打印窗口。", details: nil))
      return
    }
    let id = UUID()
    active = (id, reply)
    switch call.method {
    case "pickPhotos":
      pickPhotos(id: id)
    case "preparePhotos":
      guard let arguments = call.arguments as? [String: Any],
            let sources = arguments["sources"] as? [String],
            !sources.isEmpty, sources.allSatisfy({ !$0.isEmpty }),
            let phone = arguments["phone"] as? Bool else {
        finish(id, with: unreadable())
        return
      }
      prepareSelections(sources, phone: phone, id: id)
    default:
      guard let arguments = call.arguments as? [String: Any],
            let paths = arguments["paths"] as? [String], !paths.isEmpty,
            paths.allSatisfy({ $0.hasPrefix("/") }),
            let fill = arguments["fill"] as? Bool else {
        finish(id, with: FlutterError(code: "PRINT_INVALID_PHOTOS", message: "请选择要打印的照片。", details: nil))
        return
      }
      let paper = (arguments["paper"] as? String).flatMap(PhotoPrintPaper.init(rawValue:)) ?? .a4
      let landscape = arguments["landscape"] as? Bool ?? false
      preparePrint(paths: paths, fill: fill, paper: paper, landscape: landscape, id: id)
    }
  }

  private func finish(_ id: UUID, with value: Any?) {
    guard let current = active, current.id == id else { return }
    active = nil
    current.reply(value)
  }

  private func prepareSelections(_ sources: [String], phone: Bool, id: UUID) {
    if phone {
      let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
      guard access == .authorized || access == .limited else {
        finish(id, with: FlutterError(
          code: "PRINT_PHOTOS_UNAVAILABLE", message: "手机相册照片已无法访问，请重新选择。", details: nil
        ))
        return
      }
      PhotoAlbumPrintCopy.run(sources) { outcome in
        DispatchQueue.main.async {
          switch outcome {
          case .success(let urls):
            self.finish(id, with: urls.map(\.path))
          case .failure:
            self.finish(id, with: FlutterError(
              code: "PRINT_PHOTOS_UNAVAILABLE",
              message: "无法读取所选照片，请确认照片可访问且已下载后重试。",
              details: nil
            ))
          }
        }
      }
      return
    }
    PhotoPrintCache.queue.async {
      let copied = try? PhotoPrintCache.copyAppPhotos(sources)
      DispatchQueue.main.async {
        if let copied = copied {
          self.finish(id, with: copied.map(\.path))
        } else {
          self.finish(id, with: self.unreadable())
        }
      }
    }
  }

  private func pickPhotos(id: UUID) {
    guard let controller = presenter else {
      finish(id, with: unavailable())
      return
    }
    var configuration = PHPickerConfiguration()
    configuration.filter = .images
    configuration.selection = .ordered
    configuration.selectionLimit = 0
    configuration.preferredAssetRepresentationMode = .compatible
    let picker = PHPickerViewController(configuration: configuration)
    photoPicker = picker
    picker.delegate = self
    picker.presentationController?.delegate = self
    controller.present(picker, animated: true)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    guard picker === photoPicker, let id = active?.id else { return }
    photoPicker = nil
    picker.dismiss(animated: true)
    guard !results.isEmpty else {
      finish(id, with: [String]())
      return
    }
    PhotoPickerCopy.run(results.map(\.itemProvider)) { outcome in
      DispatchQueue.main.async {
        switch outcome {
        case .success(let urls):
          self.finish(id, with: urls.map(\.path))
        case .failure:
          self.finish(id, with: FlutterError(
            code: "PRINT_PICK_FAILED",
            message: "无法读取所选照片，请确认照片已下载到手机后重试。",
            details: nil
          ))
        }
      }
    }
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    guard presentationController.presentedViewController === photoPicker,
          let id = active?.id else { return }
    photoPicker = nil
    finish(id, with: [String]())
  }

  private func preparePrint(paths: [String], fill: Bool, paper: PhotoPrintPaper, landscape: Bool, id: UUID) {
    guard UIPrintInteractionController.isPrintingAvailable, presenter != nil else {
      finish(id, with: unavailable())
      return
    }
    let photos = paths.map { URL(fileURLWithPath: $0) }
    DispatchQueue.global(qos: .userInitiated).async {
      // Decode a small sample of each photo first so corrupt selections fail
      // before the user is asked to send any pages to the printer.
      let readable = photos.allSatisfy { url in
        autoreleasepool { decodePrintImage(url, maxPixels: 256) != nil }
      }
      DispatchQueue.main.async {
        guard readable else {
          self.finish(id, with: self.unreadable())
          return
        }
        self.presentPrint(photos: photos, fill: fill, paper: paper, landscape: landscape, id: id)
      }
    }
  }

  private func presentPrint(photos: [URL], fill: Bool, paper: PhotoPrintPaper, landscape: Bool, id: UUID) {
    guard let controller = presenter else {
      finish(id, with: unavailable())
      return
    }
    let printController = UIPrintInteractionController.shared
    let info = UIPrintInfo(dictionary: nil)
    info.jobName = "Huevia 照片"
    info.outputType = .photo
    info.orientation = landscape ? .landscape : .portrait
    let renderer = PhotoPrintPageRenderer(photos: photos, fill: fill)
    let previousDelegate = printController.delegate
    requestedPaper = paper
    printController.delegate = self
    printController.printInfo = info
    printController.printPageRenderer = renderer
    printController.showsPaperSelectionForLoadedPapers = true
    printController.showsPaperOrientation = true
    let reset: @MainActor (UIPrintInteractionController) -> Void = { controller in
      if controller.printPageRenderer === renderer {
        controller.printPageRenderer = nil
      }
      if controller.delegate === self {
        controller.delegate = previousDelegate
      }
      self.requestedPaper = .a4
    }
    let completion: UIPrintInteractionController.CompletionHandler = { printController, completed, error in
      DispatchQueue.main.async {
        guard self.active?.id == id else { return }
        reset(printController)
        if renderer.failedToReadPhoto {
          self.finish(id, with: self.unreadable())
        } else if error != nil {
          self.finish(id, with: FlutterError(
            code: "PRINT_FAILED", message: "系统未能提交打印任务，请检查打印机后重试。", details: nil
          ))
        } else {
          self.finish(id, with: completed ? "submitted" : "cancelled")
        }
      }
    }

    let didPresent: Bool
    if controller.traitCollection.userInterfaceIdiom == .pad, let view = controller.viewIfLoaded {
      let safeArea = view.safeAreaLayoutGuide.layoutFrame
      let anchor = CGRect(x: safeArea.midX, y: safeArea.maxY - 1, width: 1, height: 1)
      didPresent = printController.present(from: anchor, in: view, animated: true, completionHandler: completion)
    } else {
      didPresent = printController.present(animated: true, completionHandler: completion)
    }
    if !didPresent {
      reset(printController)
      finish(id, with: unavailable())
    }
  }

  func printInteractionController(
    _ printInteractionController: UIPrintInteractionController, choosePaper paperList: [UIPrintPaper]
  ) -> UIPrintPaper {
    let size = requestedPaper.size
    // Some printers advertise 89 × 127 mm as 3.5 × 5 in or round to whole points.
    let matches = paperList.filter { paper in
      let actual = paper.paperSize
      return abs(min(actual.width, actual.height) - size.width) <= 1
        && abs(max(actual.width, actual.height) - size.height) <= 1
    }
    return UIPrintPaper.bestPaper(forPageSize: size, withPapersFrom: matches.isEmpty ? paperList : matches)
  }

  private func unavailable() -> FlutterError {
    FlutterError(code: "PRINT_UNAVAILABLE", message: "暂时无法打开打印，请返回当前页面后重试。", details: nil)
  }

  private func unreadable() -> FlutterError {
    FlutterError(code: "PRINT_INVALID_PHOTOS", message: "有照片无法读取，请重新选择后再打印。", details: nil)
  }
}

private enum PhotoPrintPaper: String {
  case a4, photo5, photo6, photo7

  var size: CGSize {
    let pointsPerMillimeter: CGFloat = 72 / 25.4
    switch self {
    case .a4: return CGSize(width: 210 * pointsPerMillimeter, height: 297 * pointsPerMillimeter)
    case .photo5: return CGSize(width: 89 * pointsPerMillimeter, height: 127 * pointsPerMillimeter)
    case .photo6: return CGSize(width: 4 * 72, height: 6 * 72)
    case .photo7: return CGSize(width: 5 * 72, height: 7 * 72)
    }
  }
}

private enum PhotoPrintCache {
  static let queue = DispatchQueue(label: "cc.huevia.photo-print.prepare", qos: .userInitiated)
  private static let cleanOldBatches: Void = {
    guard let root = try? makeRoot() else { return }
    let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey]
    guard let entries = try? FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: keys, options: .skipsHiddenFiles
    ) else { return }
    // Run once per process, before this session can select any photos.
    let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
    for entry in entries where UUID(uuidString: entry.lastPathComponent) != nil {
      guard let info = try? entry.resourceValues(forKeys: Set(keys)),
            info.isDirectory == true, let modified = info.contentModificationDate,
            modified < cutoff else { continue }
      try? FileManager.default.removeItem(at: entry)
    }
  }()

  static func makeBatch() throws -> URL {
    _ = cleanOldBatches
    let directory = try makeRoot().appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private static func makeRoot() throws -> URL {
    let caches = try FileManager.default.url(
      for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    )
    let root = caches.appendingPathComponent("phone-photo-print", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private static func readableAppPhoto(_ path: String) -> URL? {
    guard path.hasPrefix("/") else { return nil }
    let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).resolvingSymlinksInPath()
    let photo = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard photo.pathComponents.starts(with: home.pathComponents),
          (try? photo.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
          FileManager.default.isReadableFile(atPath: photo.path) else { return nil }
    return photo
  }

  static func copyAppPhotos(_ paths: [String]) throws -> [URL] {
    let batch = try makeBatch()
    do {
      return try paths.enumerated().map { index, path in
        guard let url = readableAppPhoto(path) else { throw CocoaError(.fileReadNoSuchFile) }
        return try copyPhoto(url, to: batch, index: index)
      }
    } catch {
      try? FileManager.default.removeItem(at: batch)
      throw error
    }
  }

  static func copyPhoto(_ url: URL, to batch: URL, index: Int, fallbackExtension: String = "") throws -> URL {
    let extensionName = url.pathExtension.isEmpty ? fallbackExtension : url.pathExtension
    var copy = batch.appendingPathComponent(String(index))
    if !extensionName.isEmpty {
      copy.appendPathExtension(extensionName)
    }
    try FileManager.default.copyItem(at: url, to: copy)
    guard autoreleasepool(invoking: { decodePrintImage(copy, maxPixels: 128) != nil }) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return copy
  }
}

private final class PhotoPickerCopy {
  private let providers: [NSItemProvider]
  private let directory: URL
  private let reply: (Result<[URL], Error>) -> Void
  private var photos: [URL] = []

  private init(providers: [NSItemProvider], directory: URL, reply: @escaping (Result<[URL], Error>) -> Void) {
    self.providers = providers
    self.directory = directory
    self.reply = reply
  }

  static func run(_ providers: [NSItemProvider], reply: @escaping (Result<[URL], Error>) -> Void) {
    PhotoPrintCache.queue.async {
      do {
        let directory = try PhotoPrintCache.makeBatch()
        PhotoPickerCopy(providers: providers, directory: directory, reply: reply).copyNext()
      } catch {
        reply(.failure(error))
      }
    }
  }

  private func copyNext() {
    let index = photos.count
    guard index < providers.count else {
      reply(.success(photos))
      return
    }
    let provider = providers[index]
    let imageType = provider.registeredTypeIdentifiers
      .compactMap { UTType($0) }
      .first { $0.conforms(to: .image) } ?? .image
    provider.loadFileRepresentation(forTypeIdentifier: imageType.identifier) { url, error in
      do {
        if let error = error { throw error }
        guard let url = url else { throw CocoaError(.fileReadUnknown) }
        // The provider removes its temporary file after this callback returns.
        let copy = try PhotoPrintCache.copyPhoto(
          url, to: self.directory, index: index, fallbackExtension: imageType.preferredFilenameExtension ?? ""
        )
        self.photos.append(copy)
        PhotoPrintCache.queue.async { self.copyNext() }
      } catch {
        try? FileManager.default.removeItem(at: self.directory)
        self.reply(.failure(error))
      }
    }
  }
}

private final class PhotoAlbumPrintCopy {
  private let assets: [PHAsset]
  private let directory: URL
  private let reply: (Result<[URL], Error>) -> Void
  private var photos: [URL] = []
  private var finished = false
  private static let maxImageSize: CGFloat = 4096

  private init(assets: [PHAsset], directory: URL, reply: @escaping (Result<[URL], Error>) -> Void) {
    self.assets = assets
    self.directory = directory
    self.reply = reply
  }

  static func run(_ identifiers: [String], reply: @escaping (Result<[URL], Error>) -> Void) {
    PhotoPrintCache.queue.async {
      let found = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
      var assetsByIdentifier: [String: PHAsset] = [:]
      found.enumerateObjects { asset, _, _ in
        if asset.mediaType == .image {
          assetsByIdentifier[asset.localIdentifier] = asset
        }
      }
      let ordered = identifiers.compactMap { assetsByIdentifier[$0] }
      guard ordered.count == identifiers.count else {
        reply(.failure(CocoaError(.fileReadNoSuchFile)))
        return
      }
      do {
        let directory = try PhotoPrintCache.makeBatch()
        PhotoAlbumPrintCopy(assets: ordered, directory: directory, reply: reply).copyNext()
      } catch {
        reply(.failure(error))
      }
    }
  }

  private func copyNext() {
    let index = photos.count
    guard index < assets.count else {
      finished = true
      reply(.success(photos))
      return
    }
    let manager = PHImageManager.default()
    let options = PHImageRequestOptions()
    options.version = .current
    options.deliveryMode = .highQualityFormat
    options.resizeMode = .exact
    options.isNetworkAccessAllowed = true
    let size = CGSize(width: Self.maxImageSize, height: Self.maxImageSize)
    let request = manager.requestImage(
      for: assets[index], targetSize: size, contentMode: .aspectFit, options: options
    ) { image, info in
      if info?[PHImageResultIsDegradedKey] as? Bool == true { return }
      PhotoPrintCache.queue.async {
        guard !self.finished, self.photos.count == index else { return }
        let identifier = self.assets[index].localIdentifier
        guard PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).count == 1 else {
          self.fail(CocoaError(.fileReadNoSuchFile))
          return
        }
        if let error = info?[PHImageErrorKey] as? Error {
          self.fail(error)
        } else if let image = image, info?[PHImageCancelledKey] as? Bool != true {
          self.copy(image, at: index)
        } else {
          self.fail(CocoaError(.fileReadUnknown))
        }
      }
    }
    // Use the same per-photo iCloud deadline as the album import operation.
    PhotoPrintCache.queue.asyncAfter(deadline: .now() + 180) { [weak self] in
      guard let self = self, !self.finished, self.photos.count == index else { return }
      manager.cancelImageRequest(request)
      self.fail(CocoaError(.fileReadUnknown))
    }
  }

  private func copy(_ image: UIImage, at index: Int) {
    do {
      let url = directory.appendingPathComponent("\(index).jpg")
      try autoreleasepool {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard pixels.width.isFinite, pixels.height.isFinite,
              pixels.width > 0, pixels.height > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let scale = min(1, Self.maxImageSize / max(pixels.width, pixels.height))
        let size = CGSize(width: max(1, round(pixels.width * scale)), height: max(1, round(pixels.height * scale)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let rect = CGRect(origin: .zero, size: size)
        let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.98) {
          $0.cgContext.setFillColor(UIColor.white.cgColor)
          $0.fill(rect)
          image.draw(in: rect)
        }
        try data.write(to: url, options: .atomic)
      }
      photos.append(url)
      copyNext()
    } catch {
      fail(error)
    }
  }

  private func fail(_ error: Error) {
    finished = true
    try? FileManager.default.removeItem(at: directory)
    reply(.failure(error))
  }
}

private final class PhotoPrintPageRenderer: UIPrintPageRenderer {
  private let photos: [URL]
  private let fill: Bool
  private(set) var failedToReadPhoto = false
  // Constrain decoded pixels to one page at a time, including poster-size jobs.
  private static let maxPagePixels = 4096

  init(photos: [URL], fill: Bool) {
    self.photos = photos
    self.fill = fill
    super.init()
  }

  override var numberOfPages: Int { photos.count }

  override func drawPage(at pageIndex: Int, in rect: CGRect) {
    guard photos.indices.contains(pageIndex), rect.width > 0, rect.height > 0,
          let context = UIGraphicsGetCurrentContext() else { return }
    autoreleasepool {
      guard let photo = decodePrintImage(photos[pageIndex], maxPixels: Self.maxPagePixels) else {
        failedToReadPhoto = true
        return
      }
      let width = CGFloat(photo.width)
      let height = CGFloat(photo.height)
      let scale = fill ? max(rect.width / width, rect.height / height)
                       : min(rect.width / width, rect.height / height)
      let destination = CGRect(
        x: rect.midX - width * scale / 2, y: rect.midY - height * scale / 2,
        width: width * scale, height: height * scale
      )
      context.saveGState()
      context.clip(to: rect)
      UIImage(cgImage: photo).draw(in: destination)
      context.restoreGState()
    }
  }
}

private func decodePrintImage(_ url: URL, maxPixels: Int) -> CGImage? {
  let sourceOptions = [kCGImageSourceShouldCache as String: false] as CFDictionary
  guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
  let options: [String: Any] = [
    kCGImageSourceCreateThumbnailFromImageAlways as String: true,
    kCGImageSourceCreateThumbnailWithTransform as String: true,
    kCGImageSourceThumbnailMaxPixelSize as String: maxPixels,
    kCGImageSourceShouldCacheImmediately as String: true
  ]
  return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}
