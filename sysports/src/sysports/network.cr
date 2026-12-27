# Network: the OS's connectivity answer — is there a usable network
# right now, and is Wi-Fi the one carrying it. `state` is a
# synchronous poll (one getifaddrs walk on desktops) — cheap, but not
# free: read it when a screen needs it, not every frame.
#
# Desktops walk `getifaddrs` (Linux reads AF_PACKET hatype; BSD reads
# AF_LINK sdl_type). On macOS AF_LINK sdl_type LIES — the Wi-Fi device
# reports IFT_ETHER like every other en-interface — so the Wi-Fi
# classifier there is the system's own CoreWLAN list
# (`CWInterface.interfaceNames`), which the shard cannot reach without
# an ObjC runtime: the host installs it as `use_wifi_classifier`
# (positron wires its ObjC layer; egui its dlopen shim). An interface
# that is UP, non-loopback and holds a usable (non-link-local) address
# counts as a live connection — RUNNING wins over plain UP when both
# exist (a pulled cable keeps the address but drops the RUNNING flag).
# Windows reads GetAdaptersAddresses (iphlpapi: OperStatus up +
# IfType). Android/iOS ask their bridges — installable override.

module Sysports
  module Network
    # What carries traffic right now.
    enum State
      # No usable interface — Wi-Fi off or not associated, cable
      # pulled, airplane mode.
      Offline
      # Connected over Wi-Fi.
      Wifi
      # Ethernet / USB network adapter.
      Wired
      # Online over anything else (cellular, VPN, PPP, tunnel).
      Other
      # The platform cannot tell (no bridge installed, native walk
      # failed).
      Unknown
    end

    # Bridge override installed by the embedding framework (Android
    # ConnectivityManager, iOS NWPathMonitor); nil = native walk.
    @@override : Proc(State)?

    def self.use(override : Proc(State)?) : Nil
      @@override = override
    end

    def self.override : Proc(State)?
      @@override
    end

    def self.state : State
      if (bridge = @@override)
        return bridge.call
      end
      {% if flag?(:win32) %}
        win_state
      {% elsif flag?(:android) || flag?(:ios) %}
        State::Unknown
      {% else %}
        ifaddrs_state
      {% end %}
    end

    # True when any usable network exists (Wi-Fi, wired, other).
    def self.online? : Bool
      case state
      when State::Wifi, State::Wired, State::Other then true
      else                                              false
      end
    end

    def self.wifi? : Bool
      state == State::Wifi
    end

    # The Wi-Fi radio hardware switch — on, not necessarily
    # associated. Linux reads rfkill; nil elsewhere (macOS CoreWLAN
    # power reads crash the process on modern releases; Windows would
    # need wlanapi).
    def self.wifi_enabled? : Bool?
      {% if flag?(:linux) && !flag?(:android) %}
        linux_wifi_radio
      {% else %}
        nil
      {% end %}
    end

    # The system's Wi-Fi interface names, supplied by the host where
    # the native link-layer type cannot tell (macOS — see the file
    # comment). Memoized per call site; install once at startup.
    @@wifi_classifier : Proc(Set(String))?

    def self.use_wifi_classifier(&classifier : -> Set(String)) : Nil
      @@wifi_classifier = classifier
    end

    def self.use_wifi_classifier : Nil
      @@wifi_classifier = nil
    end

    # ── Desktop: getifaddrs ───────────────────────────────────────────
    {% unless flag?(:android) || flag?(:ios) || flag?(:win32) %}
      # libc getifaddrs — the field order of `struct ifaddrs` is
      # identical on darwin/BSD/linux; only the sockaddr shapes
      # differ, and those are declared per-platform below. C structs
      # (in the lib) so the field accessors come for free.
      lib LibIfaddrs
        fun getifaddrs(ifap : Ifaddrs**) : Int32
        fun freeifaddrs(ifa : Ifaddrs*) : Void

        struct Ifaddrs
          next : Ifaddrs*
          name : UInt8*
          flags : UInt32
          addr : Void*
          netmask : Void*
          ifu : Void*
          data : Void*
        end

        {% if flag?(:darwin) %}
          # sockaddr: sa_len, sa_family (both UInt8) — AF_INET6 is 30.
          struct SockaddrDl
            len : UInt8
            family : UInt8
            index : UInt16
            sdl_type : UInt8
          end
        {% else %}
          # linux: sockaddr_family UInt16 — AF_INET6 is 10.
          struct SockaddrLl
            family : UInt16
            protocol : UInt16
            ifindex : Int32
            hatype : UInt16
          end
        {% end %}
      end

      IFF_UP       = 0x1
      IFF_LOOPBACK = 0x8
      IFF_RUNNING  = 0x40

      {% if flag?(:darwin) %}
        AF_LINK       = 18
        LINK_FAMILY   = AF_LINK
        AF_INET_L     = 2
        AF_INET6_L    = 30
        IFT_LOOP      = 24
        IFT_ETHER     = 6
        IFT_IEEE80211 = 71
      {% else %}
        AF_PACKET        = 17
        LINK_FAMILY      = AF_PACKET
        AF_INET_L        = 2
        AF_INET6_L       = 10
        ARPHRD_LOOPBACK  = 772
        ARPHRD_ETHER     = 1
        ARPHRD_IEEE80211 = 801
      {% end %}

      private def self.sock_family(addr : Void*) : Int32
        {% if flag?(:darwin) %}
          addr.as(UInt8*)[1].to_i32
        {% else %}
          addr.as(Pointer(UInt16)).value.to_i32
        {% end %}
      end

      # Link-local (169.254.x / fe80::) is an address but not a
      # connection: awdl0 and a DHCP-less ethernet hold link-local
      # addresses while fully offline. sin_addr sits at offset 4,
      # sin6_addr at 8 — same on darwin and linux.
      private def self.usable_unicast?(addr : Void*, family : Int32) : Bool
        b = addr.as(UInt8*)
        if family == AF_INET_L
          !(b[4] == 169 && b[5] == 254)
        else
          !(b[8] == 0xfe && (b[9] & 0xc0) == 0x80)
        end
      end

      # The interface family (AF_LINK / AF_PACKET) → link kind.
      private def self.link_kind(addr : Void*) : Symbol?
        {% if flag?(:darwin) %}
          dl = addr.as(LibIfaddrs::SockaddrDl*)
          case dl.value.sdl_type
          when IFT_IEEE80211 then :wifi
          when IFT_ETHER     then :wired
          when IFT_LOOP      then :loopback
          else                    :other
          end
        {% else %}
          ll = addr.as(LibIfaddrs::SockaddrLl*)
          case ll.value.hatype
          when ARPHRD_IEEE80211 then :wifi
          when ARPHRD_ETHER     then :wired
          when ARPHRD_LOOPBACK  then :loopback
          else                       :other
          end
        {% end %}
      end

      private def self.ifaddrs_state : State
        ptr = Pointer(LibIfaddrs::Ifaddrs).null
        return State::Unknown unless LibIfaddrs.getifaddrs(pointerof(ptr)) == 0
        kinds = {} of String => Symbol
        up = Set(String).new
        running = Set(String).new
        addressed = Set(String).new
        begin
          cur = ptr
          until cur.null?
            ifa = cur.value
            cur = ifa.next
            next if ifa.name.null?
            name = String.new(ifa.name)
            if (ifa.flags & IFF_LOOPBACK) != 0
              kinds[name] = :loopback
              next
            end
            up << name if (ifa.flags & IFF_UP) != 0
            running << name if (ifa.flags & IFF_RUNNING) != 0
            next if ifa.addr.null?
            family = sock_family(ifa.addr)
            if family == LINK_FAMILY
              # macOS: the host's Wi-Fi list is the authority where
              # installed (the link-layer type says IFT_ETHER for the
              # Wi-Fi device).
              kinds[name] = {% if flag?(:darwin) %}
                if (classifier = @@wifi_classifier) &&
                   classifier.call.includes?(name)
                  :wifi
                else
                  link_kind(ifa.addr)
                end
              {% else %}
                link_kind(ifa.addr)
              {% end %}
            elsif (family == AF_INET_L || family == AF_INET6_L) &&
                  usable_unicast?(ifa.addr, family)
              addressed << name
            end
          end
        ensure
          LibIfaddrs.freeifaddrs(ptr)
        end

        # Usable = UP + an address; RUNNING beats bare UP (a pulled
        # cable keeps the address but drops the RUNNING flag).
        candidates = addressed & up
        live = candidates & running
        live = candidates if live.empty?
        return State::Offline if live.empty?

        if live.any? { |n| kinds[n]? == :wifi }
          State::Wifi
        elsif live.any? { |n| kinds[n]? == :wired }
          State::Wired
        else
          State::Other
        end
      end

      {% if flag?(:linux) %}
        # rfkill sysfs: the radio switch — a wlan node that is neither
        # soft- nor hard-blocked. nil when no wlan rfkill node exists
        # (driver without rfkill support).
        private def self.linux_wifi_radio : Bool?
          found = false
          Dir.each_child("/sys/class/rfkill") do |r|
            base = File.join("/sys/class/rfkill", r)
            type = File.read("#{base}/type").strip rescue next
            next unless type == "wlan"
            found = true
            soft = (File.read("#{base}/soft").strip == "1") rescue false
            hard = (File.read("#{base}/hard").strip == "1") rescue false
            return true unless soft || hard
          end
          found ? false : nil
        rescue
          nil
        end
      {% end %}
    {% end %}

    # ── Windows: GetAdaptersAddresses ─────────────────────────────────
    {% if flag?(:win32) %}
      @[Link("iphlpapi")]
      lib LibIphl
        # Only the prefix this port reads, in declaration order — the
        # x64 offsets of IfType/OperStatus (92/96) fall out of the
        # natural field order. Family AF_UNSPEC, GAA_SKIP_* flags: no
        # unicast list, no strings needed.
        struct AdapterAddresses
          alignment : UInt64 # union { Length, IfIndex }
          next : AdapterAddresses*
          adapter_name : UInt8*
          first_unicast : Void*
          first_anycast : Void*
          first_multicast : Void*
          first_dns_server : Void*
          dns_suffix : UInt16*
          description : UInt16*
          friendly_name : UInt16*
          physical_address : UInt8[8]
          physical_address_length : UInt32
          flags : UInt32
          mtu : UInt32
          if_type : UInt32
          oper_status : UInt32
        end

        fun GetAdaptersAddresses(family : UInt32, flags : UInt32,
                                 reserved : Void*,
                                 addresses : AdapterAddresses*,
                                 size : UInt32*) : UInt32
      end

      GAA_SKIP              = 0x2_u32 | 0x4_u32 | 0x8_u32 | 0x20_u32
      ERROR_BUFFER_OVERFLOW = 111_u32
      IF_OPER_STATUS_UP     =   1_u32
      IF_TYPE_LOOPBACK      =  24_u32
      IF_TYPE_ETHERNET      =   6_u32
      IF_TYPE_IEEE80211     =  71_u32

      # Walk the adapter list: an UP non-loopback adapter is a live
      # connection. Best kind wins (Wi-Fi over wired over other).
      private def self.win_state : State
        size = 15_000_u32
        2.times do
          count = {size // sizeof(LibIphl::AdapterAddresses), 1}.max
          buf = Pointer(LibIphl::AdapterAddresses).malloc(count)
          rc = LibIphl.GetAdaptersAddresses(0, GAA_SKIP, nil, buf, pointerof(size))
          if rc == ERROR_BUFFER_OVERFLOW
            buf.free
            next # retry with the reported size
          end
          begin
            return State::Unknown unless rc == 0
            best = State::Offline
            cur = buf
            until cur.null?
              a = cur.value
              cur = a.next
              next if a.if_type == IF_TYPE_LOOPBACK
              next unless a.oper_status == IF_OPER_STATUS_UP
              kind = case a.if_type
                     when IF_TYPE_IEEE80211 then State::Wifi
                     when IF_TYPE_ETHERNET  then State::Wired
                     else                        State::Other
                     end
              best = kind if kind == State::Wifi ||
                             (kind == State::Wired && best != State::Wifi) ||
                             (kind == State::Other && best == State::Offline)
              return State::Wifi if best == State::Wifi
            end
            return best
          ensure
            buf.free
          end
        end
        State::Unknown
      end
    {% end %}
  end
end
