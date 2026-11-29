// CanonWifiImport — Canon EOS 200D 사진을 Wi-Fi(PTP/IP)로 맥에 바로 가져오는 프로그램
// 사용법: canon-wifi-import [--ip 192.168.0.23] [--out ~/Pictures/Canon200D] [--debug]

import Foundation
import Darwin
import AppKit

// MARK: - 설정

var cameraIP: String? = nil
var outDir = (NSHomeDirectory() as NSString).appendingPathComponent("Desktop/cannon200d")
var debug = false
var watch = false
let friendlyName = Host.current().localizedName ?? "Mac mini"
let supportDir = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/CanonWifiImport")

var argIt = CommandLine.arguments.dropFirst().makeIterator()
while let a = argIt.next() {
    switch a {
    case "--ip": cameraIP = argIt.next()
    case "--out": outDir = (argIt.next().map { ($0 as NSString).expandingTildeInPath }) ?? outDir
    case "--debug": debug = true
    case "--watch": watch = true
    case "-h", "--help":
        print("""
        사용법: canon-wifi-import [--ip 카메라IP] [--out 저장폴더] [--debug]
          --ip    카메라 IP (생략하면 자동 검색, 마지막 IP 기억)
          --out   저장 폴더 (기본: ~/Desktop/cannon200d)
          --watch 계속 실행하면서 카메라가 보이면 자동으로 가져오기
        """)
        exit(0)
    default: print("알 수 없는 옵션: \(a)"); exit(1)
    }
}

let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm:ss"; return f }()
func log(_ s: String) { print(watch ? "[\(stamp.string(from: Date()))] \(s)" : s); fflush(stdout) }
func vlog(_ s: String) { if !watch || debug { log(s) } }   // 감시 모드에서는 검색 과정 생략
func dlog(_ s: String) { if debug { log("  [debug] " + s) } }

struct PTPError: Error, CustomStringConvertible { let description: String; init(_ d: String) { description = d } }

try? FileManager.default.createDirectory(atPath: supportDir, withIntermediateDirectories: true)

// 카메라는 처음 페어링한 GUID를 기억하므로 항상 같은 값을 사용
func loadGUID() -> [UInt8] {
    let p = supportDir + "/guid"
    if let d = FileManager.default.contents(atPath: p), d.count == 16 { return [UInt8](d) }
    var g = [UInt8](repeating: 0, count: 16)
    for i in 0..<16 { g[i] = UInt8.random(in: 0...255) }
    FileManager.default.createFile(atPath: p, contents: Data(g))
    return g
}
let guid = loadGUID()

// MARK: - 바이트 도우미

extension Array where Element == UInt8 {
    mutating func u16(_ v: UInt16) { append(UInt8(v & 0xff)); append(UInt8(v >> 8)) }
    mutating func u32(_ v: UInt32) { for i in 0..<4 { append(UInt8((v >> (8 * UInt32(i))) & 0xff)) } }
    mutating func utf16z(_ s: String) { for c in s.utf16 { u16(c) }; u16(0) }
}

struct Reader {
    let b: [UInt8]; var i = 0
    init(_ b: [UInt8]) { self.b = b }
    mutating func u8() -> UInt8 { guard i < b.count else { return 0 }; defer { i += 1 }; return b[i] }
    mutating func u16() -> UInt16 { UInt16(u8()) | (UInt16(u8()) << 8) }
    mutating func u32() -> UInt32 { UInt32(u16()) | (UInt32(u16()) << 16) }
    mutating func u64() -> UInt64 { UInt64(u32()) | (UInt64(u32()) << 32) }
    mutating func ptpString() -> String {
        let n = Int(u8()); guard n > 0 else { return "" }
        var cs: [UInt16] = []
        for _ in 0..<n { cs.append(u16()) }
        if cs.last == 0 { cs.removeLast() }
        return String(decoding: cs, as: UTF16.self)
    }
}

// MARK: - TCP 소켓

final class Sock {
    let fd: Int32
    init(host: String, port: UInt16, timeout: Int = 5) throws {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let ai = res else { throw PTPError("주소 해석 실패: \(host)") }
        defer { freeaddrinfo(res) }
        fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
        guard fd >= 0 else { throw PTPError("소켓 생성 실패") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        // 연결 타임아웃
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let r = connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen)
        if r != 0 && errno != EINPROGRESS { let e = String(cString: strerror(errno)); close(fd); throw PTPError("연결 실패: \(e)") }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        if poll(&pfd, 1, Int32(timeout * 1000)) <= 0 { close(fd); throw PTPError("연결 시간 초과") }
        if pfd.revents & Int16(POLLERR | POLLHUP) != 0 { close(fd); throw PTPError("연결 실패") }
        var err: Int32 = 0; var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        if err != 0 { close(fd); throw PTPError("연결 거부됨") }
        // 실제로 연결됐는지 한 번 더 확인 (없는 주소가 연결된 것처럼 보이는 경우 방지)
        var peer = sockaddr_storage(); var plen = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let ok = withUnsafeMutablePointer(to: &peer) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &plen) } }
        if ok != 0 { close(fd); throw PTPError("연결 안 됨") }
        _ = fcntl(fd, F_SETFL, flags)
        setTimeout(30)
    }
    func setTimeout(_ sec: Int) {
        var tv = timeval(tv_sec: sec, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }
    func send(_ b: [UInt8]) throws {
        var off = 0
        while off < b.count {
            let n = b.withUnsafeBytes { Darwin.send(fd, $0.baseAddress! + off, b.count - off, 0) }
            if n <= 0 { throw PTPError("전송 실패") }
            off += n
        }
    }
    func recv(_ count: Int) throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: count); var off = 0
        while off < count {
            let n = buf.withUnsafeMutableBytes { Darwin.recv(fd, $0.baseAddress! + off, count - off, 0) }
            if n <= 0 { throw PTPError(n == 0 ? "카메라가 연결을 끊었습니다" : "응답 시간 초과") }
            off += n
        }
        return buf
    }
    deinit { close(fd) }
}

// MARK: - PTP/IP 프로토콜

enum PT: UInt32 {
    case initCmdReq = 1, initCmdAck, initEventReq, initEventAck, initFail,
         opReq, opResp, event, startData, data, cancel, endData, probeReq, probeResp
}

struct Packet { let type: UInt32; let payload: [UInt8] }

func sendPacket(_ s: Sock, _ type: PT, _ payload: [UInt8]) throws {
    var b: [UInt8] = []; b.u32(UInt32(8 + payload.count)); b.u32(type.rawValue); b += payload
    try s.send(b)
}

func readPacket(_ s: Sock) throws -> Packet {
    var h = Reader(try s.recv(8))
    let len = Int(h.u32()), type = h.u32()
    guard len >= 8, len < 64 * 1024 * 1024 else { throw PTPError("잘못된 패킷 길이 \(len)") }
    let p = len > 8 ? try s.recv(len - 8) : []
    return Packet(type: type, payload: p)
}

struct Response { let code: UInt16; let params: [UInt32] }

final class Camera {
    let cmd: Sock
    var evt: Sock?
    var tid: UInt32 = 0
    var name = ""
    deinit { if let e = evt { shutdown(e.fd, SHUT_RDWR) } }   // 이벤트 스레드 정리

    init(ip: String, sock: Sock) throws {
        cmd = sock
        cmd.setTimeout(90) // 카메라 화면에서 "OK"를 누를 때까지 기다림
        var p: [UInt8] = guid
        p.utf16z(friendlyName)
        p.u32(0x0001_0000)
        try sendPacket(cmd, .initCmdReq, p)
        log("  카메라 응답 대기 중… (카메라 화면에 확인 메시지가 뜨면 OK를 누르세요)")
        let ack = try readPacket(cmd)
        if ack.type == PT.initFail.rawValue {
            var r = Reader(ack.payload)
            throw PTPError("카메라가 연결을 거부했습니다 (코드 0x\(String(r.u32(), radix: 16)))")
        }
        guard ack.type == PT.initCmdAck.rawValue else { throw PTPError("예상치 못한 응답 타입 \(ack.type)") }
        var r = Reader(ack.payload)
        let connNo = r.u32()
        r.i += 16
        name = r.ptpString0()
        cmd.setTimeout(8)   // 카메라가 꺼지면 8초 안에 끊김을 알아차림 (이벤트 조회는 0.25초마다)
        dlog("연결 번호 \(connNo), 카메라 이름 \(name)")

        let e = try Sock(host: ip, port: 15740)
        var ep: [UInt8] = []; ep.u32(connNo)
        try sendPacket(e, .initEventReq, ep)
        let eack = try readPacket(e)
        guard eack.type == PT.initEventAck.rawValue else { throw PTPError("이벤트 채널 연결 실패") }
        evt = e
        // 이벤트 채널: 카메라의 연결 확인(probe)에 응답해서 장시간 연결 유지
        e.setTimeout(0)
        Thread.detachNewThread {
            while let pk = try? readPacket(e) {
                if pk.type == PT.probeReq.rawValue { try? sendPacket(e, .probeResp, []) }
                else { dlog("이벤트 채널 패킷 \(pk.type)") }
            }
        }
    }

    /// 데이터를 받는 명령. onData가 있으면 데이터 조각을 넘겨줌(대용량 스트리밍용)
    @discardableResult
    func op(_ code: UInt16, _ params: [UInt32] = [], onStart: ((UInt64) throws -> Void)? = nil,
            onData: (([UInt8]) throws -> Void)? = nil) throws -> (Response, [UInt8]) {
        tid += 1
        var p: [UInt8] = []; p.u32(1); p.u16(code); p.u32(tid)
        for x in params { p.u32(x) }
        try sendPacket(cmd, .opReq, p)
        var data: [UInt8] = []
        while true {
            let pk = try readPacket(cmd)
            switch PT(rawValue: pk.type) {
            case .startData:
                var r = Reader(pk.payload); _ = r.u32()
                try onStart?(r.u64())
            case .data, .endData:
                let chunk = Array(pk.payload.dropFirst(4))
                if let f = onData { try f(chunk) } else { data += chunk }
            case .opResp:
                var r = Reader(pk.payload)
                let rc = r.u16(); _ = r.u32()
                var ps: [UInt32] = []
                while r.i + 4 <= pk.payload.count { ps.append(r.u32()) }
                dlog(String(format: "op 0x%04X → 0x%04X", code, rc))
                return (Response(code: rc, params: ps), data)
            case .probeReq:
                try sendPacket(cmd, .probeResp, [])
            default:
                dlog("무시한 패킷 타입 \(pk.type)")
            }
        }
    }

    func check(_ r: (Response, [UInt8]), _ what: String) throws -> [UInt8] {
        guard r.0.code == 0x2001 else { throw PTPError("\(what) 실패 (PTP 0x\(String(r.0.code, radix: 16)))") }
        return r.1
    }

    func u32Array(_ b: [UInt8]) -> [UInt32] {
        var r = Reader(b); let n = Int(r.u32())
        return (0..<n).map { _ in r.u32() }
    }
}

extension Reader {
    // InitCommandAck의 이름은 길이 없는 0-종료 UTF-16 문자열
    mutating func ptpString0() -> String {
        var cs: [UInt16] = []
        while i + 1 < b.count { let c = u16(); if c == 0 { break }; cs.append(c) }
        return String(decoding: cs, as: UTF16.self)
    }
}

struct ObjInfo {
    let storage: UInt32, format: UInt16, size: UInt32, parent: UInt32, filename: String, captureDate: String
    init(_ b: [UInt8]) {
        var r = Reader(b)
        storage = r.u32(); format = r.u16(); _ = r.u16(); size = r.u32()
        _ = r.u16(); _ = r.u32(); _ = r.u32(); _ = r.u32()   // thumb
        _ = r.u32(); _ = r.u32(); _ = r.u32()                // image w/h/depth
        parent = r.u32(); _ = r.u16(); _ = r.u32(); _ = r.u32()
        filename = r.ptpString(); captureDate = r.ptpString()
    }
}

// MARK: - 카메라 찾기

let lastIPFile = supportDir + "/last_ip"

// 주의: Canon 카메라는 접속 후 바로 끊으면 Wi-Fi를 끊어버리므로, 찾은 소켓을 그대로 재사용한다
func probe(_ ip: String, timeout: Int) -> Sock? { try? Sock(host: ip, port: 15740, timeout: timeout) }

/// SSDP(UPnP)로 Canon 카메라 검색
func ssdpSearch(seconds: Int = 3) -> [String] {
    let fd = socket(AF_INET, SOCK_DGRAM, 0); guard fd >= 0 else { return [] }
    defer { close(fd) }
    var tv = timeval(tv_sec: 1, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    var addr = sockaddr_in(); addr.sin_family = sa_family_t(AF_INET); addr.sin_port = UInt16(1900).bigEndian
    inet_pton(AF_INET, "239.255.255.250", &addr.sin_addr)
    let msg = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 2\r\nST: ssdp:all\r\n\r\n"
    var found = Set<String>()
    let end = Date().addingTimeInterval(TimeInterval(seconds))
    var sent = false
    while Date() < end {
        if !sent {
            for _ in 0..<2 {
                _ = msg.withCString { m in withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, m, strlen(m), 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } }
            }
            sent = true
        }
        var buf = [UInt8](repeating: 0, count: 2048)
        var from = sockaddr_in(); var flen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let n = withUnsafeMutablePointer(to: &from) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &flen) } }
        if n > 0 {
            let text = String(decoding: buf[0..<n], as: UTF8.self).lowercased()
            var ipb = [CChar](repeating: 0, count: 32)
            inet_ntop(AF_INET, &from.sin_addr, &ipb, 32)
            let ip = String(cString: ipb)
            if text.contains("canon") { found.insert(ip) }
        }
    }
    return Array(found)
}

/// 맥의 IPv4 대역(/24)에서 15740 포트가 열린 기기 검색
func subnetScan() -> [(String, Sock)] {
    var prefixes = Set<String>()
    var ifap: UnsafeMutablePointer<ifaddrs>?
    if getifaddrs(&ifap) == 0 {
        var p = ifap
        while let ifa = p {
            if let a = ifa.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET),
               (ifa.pointee.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 {
                var sin = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                var b = [CChar](repeating: 0, count: 32); inet_ntop(AF_INET, &sin.sin_addr, &b, 32)
                let ip = String(cString: b)
                if !ip.hasPrefix("169.254") { prefixes.insert(ip.split(separator: ".").prefix(3).joined(separator: ".")) }
            }
            p = ifa.pointee.ifa_next
        }
        freeifaddrs(ifap)
    }
    let lock = NSLock(); var hit: (String, Sock)? = nil
    let hosts = prefixes.flatMap { pre in (1...254).map { "\(pre).\($0)" } }
    let group = DispatchGroup(); let gate = DispatchSemaphore(value: 64)
    for h in hosts {
        gate.wait(); group.enter()
        DispatchQueue.global().async {
            defer { gate.signal(); group.leave() }
            lock.lock(); let done = hit != nil; lock.unlock()
            if done { return }
            if let s = probe(h, timeout: 2) { lock.lock(); if hit == nil { hit = (h, s) }; lock.unlock() }
        }
    }
    group.wait()
    return hit.map { [$0] } ?? []
}

func findCamera() -> (String, Sock)? {
    if let ip = cameraIP { return probe(ip, timeout: 5).map { (ip, $0) } }
    if let last = try? String(contentsOfFile: lastIPFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
       !last.isEmpty, let s = probe(last, timeout: 2) {
        vlog("  지난번 IP \(last)에서 카메라 발견"); return (last, s)
    }
    vlog("  UPnP로 카메라 검색 중…")
    for ip in ssdpSearch() { if let s = probe(ip, timeout: 2) { return (ip, s) } }
    vlog("  네트워크 스캔 중… (최대 몇 초)")
    return subnetScan().first
}

// MARK: - 가져오기

func folderName(_ captureDate: String) -> String {
    // "20261128T153012" → "2026-11-28"
    let d = Array(captureDate)
    if d.count >= 8, d[0..<8].allSatisfy({ $0.isNumber }) {
        return "\(String(d[0..<4]))-\(String(d[4..<6]))-\(String(d[6..<8]))"
    }
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
    return f.string(from: Date())
}

let viewerApp = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    .deletingLastPathComponent().appendingPathComponent("카메라 뷰어.app").path

/// 검토용 뷰어에 사진 띄우기
func showInViewer(_ path: String) {
    guard watch, FileManager.default.fileExists(atPath: viewerApp) else { return }
    let ext = (path as NSString).pathExtension.lowercased()
    guard ["jpg", "jpeg", "cr2", "cr3", "heic"].contains(ext) else { return }
    let t = Process(); t.launchPath = "/usr/bin/open"; t.arguments = ["-a", viewerApp, path]
    try? t.run()
}

/// 받기 시작한 사진을 뷰어에 바로 알려서 미리보기 → 점진 표시
func showPendingInViewer(part: String, final: String, size: Int) {
    guard watch, FileManager.default.fileExists(atPath: viewerApp) else { return }
    let ext = (final as NSString).pathExtension.lowercased()
    guard ["jpg", "jpeg"].contains(ext) else { return }
    let cache = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Caches/CanonWifiImport")
    try? FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true)
    let info = (cache as NSString).appendingPathComponent((final as NSString).lastPathComponent + ".canonpending")
    try? "\(part)\n\(final)\n\(size)\n".write(toFile: info, atomically: true, encoding: .utf8)
    let t = Process(); t.launchPath = "/usr/bin/open"; t.arguments = ["-a", viewerApp, info]
    try? t.run()
}

/// 파일 하나 내려받기. 반환: 새로 저장한 경로(이미 있거나 폴더면 nil)
func downloadOne(_ cam: Camera, _ h: UInt32, label: String,
                 onStart: ((_ part: String, _ final: String, _ size: Int) -> Void)? = nil) throws -> String? {
    let info = ObjInfo(try cam.check(cam.op(0x1008, [h]), "파일 정보"))
    if info.format == 0x3001 || info.filename.isEmpty { return nil } // 폴더
    let dir = (outDir as NSString).appendingPathComponent(folderName(info.captureDate))
    let path = (dir as NSString).appendingPathComponent(info.filename)
    // 뷰어에서 지운 사진은 다시 받지 않음
    let rel = folderName(info.captureDate) + "/" + info.filename
    if let skip = try? String(contentsOfFile: supportDir + "/deleted.txt", encoding: .utf8),
       skip.split(separator: "\n").contains(Substring(rel)) { return nil }
    if let a = try? FileManager.default.attributesOfItem(atPath: path),
       (a[.size] as? NSNumber)?.uint32Value == info.size { return nil }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let tmp = path + ".part"
    FileManager.default.createFile(atPath: tmp, contents: nil)
    guard let fh = FileHandle(forWritingAtPath: tmp) else { throw PTPError("파일을 만들 수 없음: \(tmp)") }
    onStart?(tmp, path, Int(info.size))
    var got = 0
    let total = max(Int(info.size), 1)
    if watch { print("[\(stamp.string(from: Date()))]", terminator: "") }
    print(String(format: "  %@ %@ (%.1f MB) ", label, info.filename, Double(info.size) / 1_048_576), terminator: "")
    fflush(stdout)
    var lastPct = -1
    do {
        let r = try cam.op(0x1009, [h], onData: { chunk in
            fh.write(Data(chunk)); got += chunk.count
            let pct = got * 10 / total
            if pct != lastPct { print("▮", terminator: ""); fflush(stdout); lastPct = pct }
        })
        try fh.close()
        _ = try cam.check(r, "다운로드")
        // 약한 Wi-Fi에서 OK 응답과 함께 잘린 파일이 온 적이 있음 → 크기가 다르면 저장하지 않고 다시 받게 함
        guard got == Int(info.size) else { throw PTPError("받은 크기 불일치 \(got)/\(info.size)") }
        try? FileManager.default.removeItem(atPath: path)
        try FileManager.default.moveItem(atPath: tmp, toPath: path)
        print(" 완료"); fflush(stdout)
        return path
    } catch {
        try? fh.close(); try? FileManager.default.removeItem(atPath: tmp)
        print(" 실패: \(error)"); fflush(stdout)
        throw error
    }
}

func enterRemoteMode(_ cam: Camera) {
    // 원격 모드 + 이벤트 모드를 켜야 카메라가 "새 파일" 이벤트를 알려줌
    _ = try? cam.op(0x9114, [1])   // SetRemoteMode
    _ = try? cam.op(0x9115, [1])   // SetEventMode
}

/// 카메라에 있는 것 중 아직 없는 파일 모두 받기
@discardableResult
func importAll(_ cam: Camera) throws -> [String] {
    let storages = cam.u32Array(try cam.check(cam.op(0x1004), "저장소 조회")).filter { $0 & 0xffff != 0 }
    dlog("저장소: \(storages.map { String($0, radix: 16) })")

    // Canon은 최상위 항목(DCIM 등 폴더)만 돌려주므로 폴더 안까지 재귀 탐색
    var handles: [UInt32] = []
    var seen = Set<UInt32>()
    for s in storages {
        for h in try walk(cam, storage: s, parent: 0xFFFF_FFFF) where seen.insert(h).inserted { handles.append(h) }
    }
    vlog("  카메라에서 \(handles.count)개 항목 확인")

    var saved: [String] = [], failed = 0
    for (n, h) in handles.enumerated() {
        do {
            if let p = try downloadOne(cam, h, label: "[\(n + 1)/\(handles.count)]") { saved.append(p) }
        } catch {
            failed += 1
            if "\(error)".contains("끊었") || "\(error)".contains("초과") || "\(error)".contains("전송 실패") { throw error }
        }
    }
    if !watch || !saved.isEmpty || failed > 0 {
        log((watch ? "" : "\n") + "완료: 새로 저장 \(saved.count)개, 이미 있음 \(handles.count - saved.count - failed)개, 실패 \(failed)개")
        if !watch { log("저장 위치: \(outDir)") }
    }
    return saved
}

/// Canon GetEvent(0x9116) 응답에서 새로 생긴 파일 번호 추출
func newObjectHandles(_ data: [UInt8]) -> [UInt32] {
    var out: [UInt32] = []
    var i = 0
    while i + 8 <= data.count {
        var r = Reader(Array(data[i..<min(i + 12, data.count)]))
        let size = Int(r.u32()), type = r.u32()
        if size < 8 || type == 0 { break }
        // 0xC181 ObjectAddedEx, 0xC1A7 ObjectAddedEx64, 0xC186 RequestObjectTransfer
        if [0xC181, 0xC1A7, 0xC186].contains(type), size >= 12 {
            out.append(r.u32())
        }
        dlog(String(format: "이벤트 0x%04X (%d바이트)", type, size))
        i += size
    }
    return out
}

/// 연결을 유지하며 셔터를 누르면 바로 받아서 뷰어에 띄움
func eventLoop(_ cam: Camera) throws {
    log("👀 촬영 대기 중 — 찍으면 바로 화면에 띄웁니다")
    while true {
        let (resp, data) = try cam.op(0x9116)   // GetEvent
        if resp.code != 0x2001 { throw PTPError("이벤트 조회 실패 (PTP 0x\(String(resp.code, radix: 16)))") }
        let hs = newObjectHandles(data)
        if !hs.isEmpty {
            var saved: [String] = []
            for h in hs {
                // 카메라가 카드에 다 쓸 때까지 잠깐 재시도
                for attempt in 0..<10 {
                    do {
                        if let p = try downloadOne(cam, h, label: "📸 새 사진") { saved.append(p); showInViewer(p) }
                        break
                    } catch {
                        if attempt == 9 || "\(error)".contains("끊었") || "\(error)".contains("전송 실패") { throw error }
                        usleep(300_000)
                    }
                }
            }
            if !saved.isEmpty { notify("새 사진 \(saved.count)장") }
        } else {
            usleep(250_000)
        }
    }
}

func walk(_ cam: Camera, storage: UInt32, parent: UInt32) throws -> [UInt32] {
    let hs = cam.u32Array(try cam.check(cam.op(0x1007, [storage, 0, parent]), "폴더 조회"))
    var out: [UInt32] = []
    for h in hs {
        // 통신 오류는 위로 던짐 (try?로 삼키면 폴더를 파일로 착각해 안의 사진을 통째로 건너뜀)
        let r = try cam.op(0x1008, [h])
        if r.0.code == 0x2001, ObjInfo(r.1).format == 0x3001 {
            let b = r.1
            dlog("폴더 탐색: \(ObjInfo(b).filename)")
            out += try walk(cam, storage: storage, parent: h)
        } else { out.append(h) }
    }
    return out
}

// MARK: - 실행

func notify(_ msg: String) {
    let t = Process(); t.launchPath = "/usr/bin/osascript"
    t.arguments = ["-e", "display notification \"\(msg)\" with title \"📷 Canon 사진 가져오기\" sound name \"Glass\""]
    try? t.run()
}

/// 한 번 실행. 반환: nil = 카메라 없음, 숫자 = 새로 저장한 개수
// MARK: 메뉴 막대 상태 아이콘

enum ConnState { case off, connecting, on }

final class StatusBar: NSObject, NSMenuDelegate {
    static let shared = StatusBar()
    var item: NSStatusItem?
    var state: ConnState = .off
    var detail = ""
    var since = Date()

    func setup() {
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let m = NSMenu(); m.delegate = self
        it.menu = m
        item = it
        apply()
    }

    func set(_ s: ConnState, _ d: String = "") {
        DispatchQueue.main.async {
            if s != self.state { self.since = Date() }
            self.state = s; self.detail = d
            self.apply()
        }
    }

    private func icon() -> NSImage? {
        let (name, color): (String, NSColor) = {
            switch state {
            case .on: return ("camera.fill", .systemGreen)
            case .connecting: return ("camera.fill", .systemYellow)
            case .off: return ("camera", .secondaryLabelColor)
            }
        }()
        let base = NSImage(systemSymbolName: name, accessibilityDescription: "카메라 연결 상태")
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            .applying(.init(paletteColors: [color]))
        let img = base?.withSymbolConfiguration(cfg)
        img?.isTemplate = (state == .off)   // 끊김은 메뉴 막대 기본색(흑/백)으로
        return img
    }

    func apply() {
        guard let b = item?.button else { return }
        b.image = icon()
        b.appearsDisabled = (state == .off)   // 연결 안 됨: 흐린 회색
        b.toolTip = statusText()
    }

    func statusText() -> String {
        switch state {
        case .on: return "✅ 연결됨: \(detail)"
        case .connecting: return "📶 카메라 연결 중… \(detail)"
        case .off: return "⛔️ 카메라 연결 안 됨"
        }
    }

    // 메뉴를 열 때마다 최신 정보로 다시 만들기
    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        let head = NSMenuItem(title: statusText(), action: nil, keyEquivalent: ""); head.isEnabled = false
        m.addItem(head)
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        let sinceTitle = state == .off ? "\(f.string(from: since))부터 연결 안 됨" : "\(f.string(from: since))부터 \(state == .on ? "연결됨" : "연결 시도 중")"
        let s2 = NSMenuItem(title: sinceTitle, action: nil, keyEquivalent: ""); s2.isEnabled = false
        m.addItem(s2)
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        let today = (outDir as NSString).appendingPathComponent(df.string(from: Date()))
        let n = ((try? FileManager.default.contentsOfDirectory(atPath: today)) ?? []).filter { !$0.hasSuffix(".part") && !$0.hasPrefix(".") }.count
        let s3 = NSMenuItem(title: "오늘 받은 사진: \(n)장", action: nil, keyEquivalent: ""); s3.isEnabled = false
        m.addItem(s3)
        if state == .off {
            let tip = NSMenuItem(title: "카메라: Wi-Fi 기능 → 컴퓨터 아이콘을 고르세요", action: nil, keyEquivalent: ""); tip.isEnabled = false
            m.addItem(tip)
        }
        m.addItem(.separator())
        add(m, "카메라 뷰어 열기", #selector(openViewer))
        add(m, "사진 폴더 열기", #selector(openFolder))
        add(m, "기록(로그) 보기", #selector(openLog))
        m.addItem(.separator())
        add(m, "자동 가져오기 끄기", #selector(turnOff))
    }
    private func add(_ m: NSMenu, _ t: String, _ a: Selector) {
        let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; m.addItem(i)
    }
    @objc func openViewer() {
        let t = Process(); t.launchPath = "/usr/bin/open"; t.arguments = ["-a", viewerApp]; try? t.run()
    }
    @objc func openFolder() {
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: outDir))
    }
    @objc func openLog() {
        NSWorkspace.shared.open(URL(fileURLWithPath: (NSHomeDirectory() as NSString).appendingPathComponent("Library/Logs/CanonWifiImport.log")))
    }
    @objc func turnOff() {
        let a = NSAlert()
        a.messageText = "자동 가져오기를 끌까요?"
        a.informativeText = "카메라 사진을 더 이상 자동으로 가져오지 않습니다. 다시 켜려면 ~/CanonImport/install-auto.sh 를 실행하세요."
        a.addButton(withTitle: "끄기"); a.addButton(withTitle: "취소")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().path
        let t = Process(); t.launchPath = "/bin/zsh"; t.arguments = [dir + "/uninstall-auto.sh"]; try? t.run()
    }
}

// MARK: 연결 상태 알림 + 뷰어 자동 실행/종료

var currentIP = ""
var isConnected = false          // 카메라와 연결된 상태인지
var connectingShown = false      // "연결 중" 알림을 이미 띄웠는지 (반복 방지)
let viewerBundleID = "com.kyeokyeo.canon-viewer"

func launchViewer() {
    guard watch, FileManager.default.fileExists(atPath: viewerApp) else { return }
    let t = Process(); t.launchPath = "/usr/bin/open"; t.arguments = ["-a", viewerApp]
    try? t.run()
}

func quitViewer() {
    for a in NSRunningApplication.runningApplications(withBundleIdentifier: viewerBundleID) { a.terminate() }
}

func setConnecting() {
    guard watch, !isConnected, !connectingShown else { return }
    connectingShown = true
    StatusBar.shared.set(.connecting)
    notify("📶 카메라 연결 중…")
}

func setConnected(_ name: String) {
    guard watch else { return }
    isConnected = true; connectingShown = false
    StatusBar.shared.set(.on, name + (currentIP.isEmpty ? "" : " (\(currentIP))"))
    notify("✅ \(name) 연결되었습니다")
    launchViewer()
}

func setDisconnected() {
    guard watch else { return }
    if isConnected {
        notify("⛔️ 카메라 연결이 종료되었습니다")
        quitViewer()
    }
    isConnected = false
    StatusBar.shared.set(.off)
}

func runOnce() throws -> Int? {
    guard let (ip, sock) = findCamera() else {
        if connectingShown { connectingShown = false; StatusBar.shared.set(.off) }
        return nil
    }
    log("카메라 발견: \(ip)")
    currentIP = ip
    setConnecting()
    try? ip.write(toFile: lastIPFile, atomically: true, encoding: .utf8)
    let cam = try Camera(ip: ip, sock: sock)
    log("✓ 연결됨: \(cam.name.isEmpty ? "카메라" : cam.name)")
    _ = try? cam.op(0x1002, [1])   // OpenSession
    setConnected(cam.name.isEmpty ? "카메라" : cam.name)
    enterRemoteMode(cam)
    if watch { _ = try? cam.op(0x9116) }   // 처음 쏟아지는 설정 이벤트 비우기
    let saved = try importAll(cam)
    if watch {
        if !saved.isEmpty { notify("새 사진 \(saved.count)장을 가져왔어요"); if let last = saved.last { showInViewer(last) } }
        try eventLoop(cam)   // 연결이 끊길 때까지 계속
    }
    _ = try? cam.op(0x1003)        // CloseSession
    return saved.count
}

log("📷 Canon Wi-Fi 가져오기 — 이 맥 이름: \"\(friendlyName)\"" + (watch ? " (자동 감시 모드)" : ""))

if watch {
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)   // Dock에는 안 보이고 메뉴 막대에만
  StatusBar.shared.setup()
  Thread.detachNewThread {
    while true {
        do {
            if try runOnce() != nil { setDisconnected(); sleep(3); continue }
        } catch {
            log(isConnected ? "⛔️ 카메라 연결 종료 (\(error)) — 다시 켜지면 자동으로 연결합니다"
                            : "  연결 시도 실패 (\(error)) — 다시 찾는 중")
            setDisconnected()
        }
        sleep(3)
    }
  }
  app.run()
}

do {
    guard let n = try runOnce() else {
        log("""
        ✗ 카메라를 찾지 못했습니다.
          1) 카메라: 메뉴 → 무선 통신 설정 → Wi-Fi 기능 → 컴퓨터 아이콘(EOS Utility 원격 제어)
          2) 맥미니와 같은 공유기 네트워크에 연결하고 "컴퓨터에서 페어링 소프트웨어를 시작하세요" 화면에서 대기
          3) 카메라의 정보 화면에서 IP를 확인했다면 --ip 로 직접 지정할 수 있습니다
        """)
        exit(2)
    }
    _ = n
} catch {
    log("✗ 오류: \(error)")
    exit(1)
}
