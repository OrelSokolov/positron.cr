require "log"
require "../../adapters/macos/objc"
require "./adapter"

module Positron::Plugins
  # CoreMedia / CoreVideo / libdispatch C entry points used by the
  # adapter below (new symbols — no clash with the one-fun-per-C-symbol
  # rule; the iOS twin in `ios.cr` is flag-gated out of darwin builds).
  # Everything Objective-C still goes through `Adapters::MacOS::ObjC`.
  @[Link(framework: "CoreMedia")]
  lib LibCoreMedia
    fun CMSampleBufferGetImageBuffer(sample_buffer : Void*) : Void*
  end

  @[Link(framework: "CoreVideo")]
  lib LibCoreVideo
    fun CVPixelBufferRetain(pixel_buffer : Void*) : Void*
    fun CVPixelBufferRelease(pixel_buffer : Void*) : Int32
    fun CVPixelBufferGetWidth(pixel_buffer : Void*) : UInt64
    fun CVPixelBufferGetHeight(pixel_buffer : Void*) : UInt64
    fun CVPixelBufferGetBytesPerRow(pixel_buffer : Void*) : UInt64
    fun CVPixelBufferGetBaseAddress(pixel_buffer : Void*) : Void*
    fun CVPixelBufferLockBaseAddress(pixel_buffer : Void*, lock_flags : UInt64) : Int32
    fun CVPixelBufferUnlockBaseAddress(pixel_buffer : Void*, unlock_flags : UInt64) : Int32
  end

  # dispatch_* lives in libSystem on darwin targets (no extra @[Link]).
  lib LibDispatch
    fun dispatch_queue_create(label : UInt8*, attr : Void*) : Void*
  end

  # macOS camera adapter: in-process AVFoundation capture driven through
  # the pure-Crystal ObjC runtime layer (`Adapters::MacOS::ObjC`) — the
  # port of the iOS twin (`ios.cr`) onto the macOS flavour of the layer.
  #
  # Why native capture on macOS at all: WKWebView's `getUserMedia` works
  # (the WKUIDelegate grant + a bundled TCC identity — see
  # `examples/camera`), but the frames stay inside the WebContent/GPU
  # XPC processes. Apps that need pixels host-side (processing, saving,
  # feeding back through the bridge) get them through this adapter: the
  # frontend starts capture with `camera.start` and pulls frames over
  # the app's custom URI scheme (`/native-frame`, 12-byte header + RGBA
  # — see `examples/camera`).
  #
  # Frame flow is PULL-based: the sample-buffer delegate only parks the
  # newest CVPixelBuffer in an atomic slot; `latest_frame` (called on
  # the GUI thread from the app's URI-scheme handler) converts BGRA→RGBA
  # and hands the bytes to the frontend.
  class MacosCameraAdapter < CameraAdapter
    # The pure-Crystal ObjC runtime layer (same alias idiom as the other
    # macOS plugin adapters, e.g. `plugins/notifications/macos.cr`).
    private OBJC = Positron::Adapters::MacOS::ObjC
    private LIB_OBJC = Positron::Adapters::MacOS::LibObjC

    @session : Pointer(Void) = Pointer(Void).null
    @output : Pointer(Void) = Pointer(Void).null

    def initialize
    end

    def supported? : Bool
      true
    end

    def devices : Array({id: String, label: String})
      list = [] of {id: String, label: String}
      each_device { |d| list << device_entry(d) }
      if list.empty?
        # Unauthorized apps see an empty discovery list — keep the
        # default device in the picker so the error after `start` says
        # what actually failed (permission), not "no camera".
        if d = default_device
          list << device_entry(d)
        end
      end
      list
    end

    def start(device_id : String?, width : Int32, height : Int32) : String?
      stop
      # No TCC pre-check: like on iOS, `authorizationStatusForMediaType:`
      # is skipped (the iOS toolchain crashes inside the TCC IMP — see
      # `ios.cr`), and it is optional here too — macOS raises the TCC
      # prompt itself when the device input is created, and a denial
      # surfaces through `deviceInputWithDevice:error:`'s error. Note
      # the prompt only appears for a bundled binary with
      # NSCameraUsageDescription (`rake build:camera_app` — a bare
      # binary inherits the terminal's TCC identity).

      dev = Pointer(Void).null
      if device_id && !device_id.empty?
        dev = OBJC.send1(OBJC.cls("AVCaptureDevice"), OBJC.sel("deviceWithUniqueID:"), OBJC.nsstr(device_id))
      end
      dev = discover_first if dev.null?
      dev = default_device if dev.null?
      return "no camera device" if dev.null?

      err_buf = Pointer(Pointer(Void)).malloc(1)
      err_buf.value = Pointer(Void).null
      input = OBJC.send2(OBJC.cls("AVCaptureDeviceInput"), OBJC.sel("deviceInputWithDevice:error:"), dev, err_buf.as(Void*))
      if input.null?
        err = err_buf.value
        detail = err.null? ? "?" : (OBJC.to_s(OBJC.send0(err, OBJC.sel("localizedDescription"))) || "?")
        return "device input: #{detail}"
      end

      session = OBJC.send0(OBJC.cls("AVCaptureSession"), OBJC.sel("new"))
      preset = preset_for(width, height)
      if OBJC.send1_b(session, OBJC.sel("canSetSessionPreset:"), OBJC.nsstr(preset))
        OBJC.send1(session, OBJC.sel("setSessionPreset:"), OBJC.nsstr(preset))
      end
      OBJC.send1(session, OBJC.sel("addInput:"), input)

      output = OBJC.send0(OBJC.cls("AVCaptureVideoDataOutput"), OBJC.sel("new"))
      # videoSettings = @{kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA}
      # — the constant's string value is @"PixelFormatType", the pixel
      # format is 'BGRA' = 0x42475241.
      dict = OBJC.send0(OBJC.cls("NSMutableDictionary"), OBJC.sel("dictionary"))
      number = OBJC.send1(OBJC.cls("NSNumber"), OBJC.sel("numberWithInt:"), OBJC.int_arg(0x42475241))
      OBJC.send2(dict, OBJC.sel("setObject:forKey:"), number, OBJC.nsstr("PixelFormatType"))
      OBJC.send1(output, OBJC.sel("setVideoSettings:"), dict)
      OBJC.send1(output, OBJC.sel("setAlwaysDiscardsLateVideoFrames:"), OBJC.bool_arg(true))
      OBJC.send1(session, OBJC.sel("addOutput:"), output)

      delegate = build_capture_delegate
      queue = LibDispatch.dispatch_queue_create("positron.camera", Pointer(Void).null)
      OBJC.send2(output, OBJC.sel("setSampleBufferDelegate:queue:"), delegate, queue)
      Log.info { "camera: session configured, starting" }
      # startRunning blocks for the HW spin-up (~1s); acceptable once
      # per start from the command fiber.
      OBJC.send0(session, OBJC.sel("startRunning"))
      Log.info { "camera: session running" }

      @session, @output = session, output
      self.running = true
      nil
    end

    def stop : Nil
      unless @session.null?
        OBJC.send0(@session, OBJC.sel("stopRunning"))
        OBJC.send2(@output, OBJC.sel("setSampleBufferDelegate:queue:"),
          Pointer(Void).null, Pointer(Void).null)
      end
      @session = @output = Pointer(Void).null
      self.running = false
      if pb = @@slot.swap(Pointer(Void).null)
        LibCoreVideo.CVPixelBufferRelease(pb)
      end
    end

    # Reused RGBA output buffer (the CameraAdapter contract: bytes
    # valid until the next call). Re-allocation only on a dimension
    # change — a fresh 8 MB slice per frame at 1080p/30 meant ~250 MB/s
    # of GC churn, and the Boehm pauses dropped frames and froze the
    # GUI run loop.
    @frame_buf : Bytes = Bytes.empty

    def latest_frame : {width: Int32, height: Int32, bytes: Bytes}?
      pb = @@slot.swap(Pointer(Void).null)
      return nil if pb.null?

      begin
        width = LibCoreVideo.CVPixelBufferGetWidth(pb).to_i32
        height = LibCoreVideo.CVPixelBufferGetHeight(pb).to_i32
        return nil if width <= 0 || height <= 0

        bytes_per_row = LibCoreVideo.CVPixelBufferGetBytesPerRow(pb)
        LibCoreVideo.CVPixelBufferLockBaseAddress(pb, 1) # kCVPixelBufferLock_ReadOnly
        base = LibCoreVideo.CVPixelBufferGetBaseAddress(pb).as(UInt8*)
        need = width.to_i64 * height * 4
        @frame_buf = Bytes.new(need) if @frame_buf.size != need
        bytes = @frame_buf

        # Fast BGRA→RGBA: memcpy each (possibly strided) row, then swap
        # the B/R bytes in place with a tight pointer loop. The naive
        # bounds-checked per-pixel loop costs ~140 ms per 1080p frame —
        # enough to cap the whole pipeline at single-digit fps.
        dst = bytes.to_unsafe
        row_bytes = width * 4
        height.times do |y|
          (base + y.to_i64 * bytes_per_row).copy_to(dst + y.to_i64 * row_bytes, row_bytes)
        end
        i = 0_i64
        n = row_bytes.to_i64 * height
        while i < n
          b = dst[i]              # B
          dst[i] = dst[i + 2]     # R <- B slot (BGRA → RGBA)
          dst[i + 2] = b          # B <- old R slot
          dst[i + 3] = 255        # A (defensive; camera BGRA is opaque)
          i += 4
        end

        {width: width, height: height, bytes: bytes}
      ensure
        LibCoreVideo.CVPixelBufferUnlockBaseAddress(pb, 1)
        LibCoreVideo.CVPixelBufferRelease(pb)
      end
    end

    # --- Internals ---

    # The latest retained CVPixelBufferRef, shared between the capture
    # queue and the GUI thread. Pointer-sized atomic swap only — no
    # lock, no allocation.
    @@slot = Atomic(Pointer(Void)).new(Pointer(Void).null)

    # Sample-buffer delegate IMP (assigned inside a method, never as a
    # class-body initializer — see the IMP note in AGENTS.md). Runs on
    # the capture queue's OWN thread — a foreign thread for the Crystal
    # runtime: only pointer-sized operations here, no allocation, no
    # fibers, no GC-managed objects, or Boehm GC crashes.
    @@capture_imp : Proc(Void*, Void*, Void*, Void*, Void*, Nil)?

    private def build_capture_delegate : Pointer(Void)
      objc_class = OBJC.new_class("PositronAVCaptureDelegate")
      OBJC.add_protocol(objc_class, "AVCaptureVideoDataOutputSampleBufferDelegate")
      @@capture_imp = ->(_self : Void*, _cmd : Void*, _output : Void*, sample_buffer : Void*, _connection : Void*) {
        pb = LibCoreMedia.CMSampleBufferGetImageBuffer(sample_buffer)
        unless pb.null?
          LibCoreVideo.CVPixelBufferRetain(pb)
          if old = @@slot.swap(pb)
            LibCoreVideo.CVPixelBufferRelease(old)
          end
        end
      }
      LIB_OBJC.class_addMethod(
        objc_class,
        OBJC.sel("captureOutput:didOutputSampleBuffer:fromConnection:"),
        @@capture_imp.not_nil!.pointer.as(Void*),
        "v@:@@@")
      OBJC.send0(objc_class, OBJC.sel("new"))
    end

    private def each_device(& : Pointer(Void) -> Nil) : Nil
      types = OBJC.send0(OBJC.cls("NSMutableArray"), OBJC.sel("array"))
      OBJC.send1(types, OBJC.sel("addObject:"), OBJC.nsstr("AVCaptureDeviceTypeBuiltInWideAngleCamera"))
      OBJC.send1(types, OBJC.sel("addObject:"), OBJC.nsstr("AVCaptureDeviceTypeExternal"))
      session = OBJC.send3(OBJC.cls("AVCaptureDeviceDiscoverySession"),
        OBJC.sel("discoverySessionWithDeviceTypes:mediaType:position:"),
        types, OBJC.nsstr("video"), OBJC.int_arg(0)) # position: unspecified
      devices = OBJC.send0(session, OBJC.sel("devices"))
      count = OBJC.send0_i(devices, OBJC.sel("count"))
      count.times do |i|
        yield OBJC.send1(devices, OBJC.sel("objectAtIndex:"), OBJC.int_arg(i))
      end
    end

    private def discover_first : Pointer(Void)
      found = Pointer(Void).null
      each_device do |d|
        found = d if found.null?
      end
      found
    end

    private def default_device : Pointer(Void)
      if cls = OBJC.cls?("AVCaptureDevice")
        OBJC.send1(cls, OBJC.sel("defaultDeviceWithMediaType:"), OBJC.nsstr("video"))
      else
        Pointer(Void).null
      end
    end

    private def device_entry(dev : Pointer(Void)) : {id: String, label: String}
      {
        id:    OBJC.to_s(OBJC.send0(dev, OBJC.sel("uniqueID"))) || "",
        label: OBJC.to_s(OBJC.send0(dev, OBJC.sel("localizedName"))) || "Camera",
      }
    end

    private def preset_for(width : Int32, height : Int32) : String
      if width <= 640 || height <= 480
        "AVCaptureSessionPreset640x480"
      elsif width <= 1280 || height <= 720
        "AVCaptureSessionPreset1280x720"
      else
        "AVCaptureSessionPresetHigh"
      end
    end
  end
end
