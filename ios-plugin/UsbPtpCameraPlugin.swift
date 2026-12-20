import Foundation
import Capacitor
import Network
import Photos
import UIKit

@objc(UsbPtpCameraPlugin)
public class UsbPtpCameraPlugin: CAPPlugin {

    private struct TvGalleryItem {
        let id: String
        let name: String
        let project: String
        let mime: String
        let fileName: String
        let ts: Int64
    }

    private let ioQueue = DispatchQueue(label: "com.lensalink.pro.io", qos: .userInitiated)
    private let stateLock = NSLock()

    // Live TV HTTP server state
    private var tvListener: NWListener?
    private var tvPort: UInt16 = 8080
    private var tvRunning = false
    private var tvPhotoBytes: Data?
    private var tvPhotoMime = "image/jpeg"
    private var tvPhotoId = ""
    private var tvPhotoName = ""
    private var tvProjectName = "LensaLink Pro"
    private var tvFolderUrl = ""
    private var tvQrBytes: Data?
    private var tvQrVersion = "1"
    private var tvGallery: [TvGalleryItem] = []

    // Wi-Fi FTP server state
    private var ftpListener: NWListener?
    private var ftpPort: UInt16 = 2221
    private var ftpRunning = false
    private var ftpUser = "lensalink"
    private var ftpPass = "pro2026"

    private lazy var tvGalleryDir: URL = {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("tv_gallery", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }()

    // MARK: - Helpers

    private func decodeDataUrl(_ raw: String?) -> Data? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        let b64: String
        if let comma = raw.firstIndex(of: ",") {
            b64 = String(raw[raw.index(after: comma)...])
        } else {
            b64 = raw
        }
        return Data(base64Encoded: b64, options: .ignoreUnknownCharacters)
    }

    private func detectMime(_ raw: String?) -> String {
        guard let raw = raw else { return "image/jpeg" }
        if raw.hasPrefix("data:image/png") { return "image/png" }
        if raw.hasPrefix("data:image/webp") { return "image/webp" }
        return "image/jpeg"
    }

    private func jsonEscape(_ s: String) -> String {
        return s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }

    private func isPrivateLanIp(_ ip: String) -> Bool {
        if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") { return true }
        if ip.hasPrefix("172.") {
            let parts = ip.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]) {
                return second >= 16 && second <= 31
            }
        }
        return false
    }

    private func findLocalIpAddress() -> String {
        var preferredLan: String?
        var fallbackLan: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return "" }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let iface = ptr.pointee
            let addrFamily = iface.ifa_addr.pointee.sa_family
            if addrFamily != UInt8(AF_INET) { continue }
            let name = String(cString: iface.ifa_name).lowercased()
            // Skip loopback, cellular, VPN
            if name.hasPrefix("lo") || name.hasPrefix("pdp_ip") || name.hasPrefix("utun")
                || name.hasPrefix("ipsec") || name.hasPrefix("awdl") || name.hasPrefix("llw") {
                continue
            }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            getnameinfo(iface.ifa_addr, socklen_t(iface.ifa_addr.pointee.sa_len),
                        &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST)
            let ip = String(cString: hostname)
            if ip.isEmpty || ip.hasPrefix("127.") || ip.hasPrefix("169.254.") { continue }
            let preferred = name.hasPrefix("en") || name.hasPrefix("bridge") || name.hasPrefix("ap")
            if preferred && isPrivateLanIp(ip) {
                if preferredLan == nil { preferredLan = ip }
            } else if isPrivateLanIp(ip) && fallbackLan == nil {
                fallbackLan = ip
            }
        }
        return preferredLan ?? fallbackLan ?? ""
    }

    // MARK: - USB PTP stubs (iOS restricts raw USB OTG PTP)

    @objc func connectCamera(_ call: CAPPluginCall) {
        call.reject("Mode kabel USB PTP tidak didukung bebas di iOS. Gunakan mode Wi-Fi FTP dari kamera ke iPhone.")
    }

    @objc func getConnectionStatus(_ call: CAPPluginCall) {
        call.resolve([
            "connected": false,
            "model": "",
            "platform": "ios",
            "usbSupported": false
        ])
    }

    @objc func disconnectCamera(_ call: CAPPluginCall) {
        call.resolve(["disconnected": true])
    }

    @objc func capturePhoto(_ call: CAPPluginCall) {
        call.reject("Remote shutter kabel USB tidak tersedia di iOS.")
    }

    @objc func ackPhoto(_ call: CAPPluginCall) {
        call.resolve(["ok": true])
    }

    @objc func flushPendingPhotos(_ call: CAPPluginCall) {
        call.resolve(["flushed": 0])
    }

    // MARK: - Save Image to iOS Photos Library

    @objc func saveImageToGallery(_ call: CAPPluginCall) {
        guard let raw = call.getString("base64"), let data = decodeDataUrl(raw), let image = UIImage(data: data) else {
            call.reject("Data gambar tidak valid.")
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            if status == .authorized || status == .limited {
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.creationRequestForAsset(from: image)
                }) { success, error in
                    if success {
                        call.resolve(["saved": true])
                    } else {
                        call.reject("Gagal menyimpan foto ke Galeri iOS: \(error?.localizedDescription ?? "unknown")")
                    }
                }
            } else {
                call.reject("Izin akses Galeri Foto ditolak di Pengaturan iOS.")
            }
        }
    }

    // MARK: - Local IP

    @objc func getLocalIp(_ call: CAPPluginCall) {
        call.resolve(["ip": findLocalIpAddress()])
    }

    // MARK: - Disk-backed TV Gallery

    private func makeSafeFileName(id: String, mime: String) -> String {
        let ext = mime.lowercased().contains("png") ? ".png" : ".jpg"
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let cleaned = id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let safe = String(cleaned.prefix(64))
        return "\(safe)_\(abs(id.hashValue))\(ext)"
    }

    private func pushTvGallery(id: String, name: String, project: String, mime: String, bytes: Data, ts: Int64) {
        let fileName = makeSafeFileName(id: id, mime: mime)
        let outUrl = tvGalleryDir.appendingPathComponent(fileName)
        do {
            try bytes.write(to: outUrl, options: .atomic)
        } catch {
            return
        }
        stateLock.lock()
        tvGallery.removeAll { $0.id == id }
        let item = TvGalleryItem(id: id, name: name, project: project, mime: mime, fileName: fileName, ts: ts)
        if let idx = tvGallery.firstIndex(where: { $0.ts <= ts }) {
            tvGallery.insert(item, at: idx)
        } else {
            tvGallery.append(item)
        }
        stateLock.unlock()
    }

    private func removeTvGallery(id: String) {
        var removedFile: String?
        stateLock.lock()
        if let idx = tvGallery.firstIndex(where: { $0.id == id }) {
            removedFile = tvGallery[idx].fileName
            tvGallery.remove(at: idx)
        }
        stateLock.unlock()
        if let fn = removedFile {
            try? FileManager.default.removeItem(at: tvGalleryDir.appendingPathComponent(fn))
        }
    }

    private func clearTvGallery() {
        stateLock.lock()
        tvGallery.removeAll()
        stateLock.unlock()
        if let files = try? FileManager.default.contentsOfDirectory(at: tvGalleryDir, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
    }

    private func buildTvGalleryJson() -> String {
        stateLock.lock()
        let items = tvGallery
        stateLock.unlock()
        var out = "["
        for (i, item) in items.enumerated() {
            if i > 0 { out += "," }
            out += "{\"id\":\"\(jsonEscape(item.id))\",\"name\":\"\(jsonEscape(item.name))\",\"project\":\"\(jsonEscape(item.project))\"}"
        }
        out += "]"
        return out
    }

    private func buildTvHtml() -> String {
        return """
        <!DOCTYPE html><html lang="id"><head><meta charset="UTF-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>LensaLink Pro — Live TV Display</title>
        <style>
        *{box-sizing:border-box;margin:0;padding:0;user-select:none}
        html,body{width:100%;height:100%;background:#000;color:#fff;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif;overflow:hidden}
        #topNav{position:fixed;top:14px;left:14px;z-index:40;display:flex;gap:6px;padding:5px;border-radius:999px;background:rgba(15,15,18,.82);border:1px solid rgba(255,255,255,.16);backdrop-filter:blur(10px)}
        .navBtn{border:0;background:transparent;color:#d1d5db;font-size:12px;font-weight:700;padding:7px 14px;border-radius:999px;cursor:pointer}
        .navBtn.active{background:#800000;color:#fff}
        .view{position:fixed;inset:0;display:none}.view.active{display:flex}
        #liveView{align-items:center;justify-content:center;background:#000}
        #photo{max-width:100vw;max-height:100vh;object-fit:contain;display:none}
        #empty{text-align:center;padding:24px;color:#d1d5db}
        #empty .badge{display:inline-block;margin-bottom:14px;padding:6px 14px;border-radius:999px;background:#800000;color:#fff;font-size:12px;font-weight:700;letter-spacing:1.5px}
        #empty .brand{color:#fff;font-size:28px;font-weight:800;margin-bottom:8px}
        #qrCard{position:fixed;right:20px;bottom:20px;width:190px;background:rgba(12,12,14,.92);border:2px solid #800000;border-radius:16px;padding:8px;display:none;z-index:20}
        #qrWrap{background:#fff;border-radius:10px;padding:6px}#qrImg{width:100%;display:block;border-radius:6px}
        #qrFoot{margin-top:6px;text-align:center;color:#fca5a5;font-size:10px;font-weight:800}
        #galleryView{flex-direction:column;background:#0a0a0c;padding:68px 18px 20px;overflow-y:auto}
        #galleryHead{display:flex;align-items:center;justify-content:space-between;margin-bottom:14px}
        #galleryGrid{display:grid;grid-template-columns:repeat(auto-fill,minmax(170px,1fr));gap:12px;width:100%}
        .gItem{position:relative;aspect-ratio:4/3;background:#141418;border:1px solid #26262c;border-radius:12px;overflow:hidden;cursor:pointer}
        .gItem img{width:100%;height:100%;object-fit:cover;display:block}
        .gName{position:absolute;left:0;right:0;bottom:0;padding:6px 8px;background:linear-gradient(transparent,rgba(0,0,0,.85));font-size:10px;color:#e5e7eb;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
        #qrView{flex-direction:column;align-items:center;justify-content:center;background:#fff;color:#111318;padding:68px 24px 24px;text-align:center;gap:16px}
        #qrBigBox{width:min(360px,78vw);aspect-ratio:1/1;background:#fff;border:3px solid #800000;border-radius:24px;padding:16px;display:flex;align-items:center;justify-content:center}
        #qrBigImg{width:100%;height:100%;object-fit:contain;display:none}
        #lightbox{position:fixed;inset:0;z-index:60;background:rgba(0,0,0,.95);display:none;flex-direction:column;align-items:center;justify-content:center;padding:18px;gap:12px}
        #lightbox.open{display:flex}#lbImg{max-width:94vw;max-height:78vh;object-fit:contain;border-radius:8px}
        .lbBtn{padding:9px 18px;border-radius:999px;border:1px solid #4b5563;background:#1f2937;color:#fff;font-size:12px;font-weight:700;text-decoration:none;cursor:pointer}
        .lbBtn.primary{background:#800000;border-color:#800000}
        </style></head><body>
        <div id="topNav"><button type="button" class="navBtn active" data-tab="live">Live</button><button type="button" class="navBtn" data-tab="gallery">Galeri <span id="navCount"></span></button><button type="button" class="navBtn" data-tab="qr">QR Code</button></div>
        <div id="liveView" class="view active"><img id="photo" alt="Live Photo"/><div id="empty"><div class="badge">LIVE TV DISPLAY</div><div class="brand" id="projTitle">LensaLink Pro</div><div class="sub">Menunggu foto pertama masuk...</div></div><div id="qrCard"><div id="qrWrap"><img id="qrImg" alt="QR"/></div><div id="qrFoot">SCAN DOWNLOAD FOTO</div></div></div>
        <div id="galleryView" class="view"><div id="galleryHead"><b>Semua Foto di Aplikasi</b><span id="galleryCount">0 foto</span></div><div id="galleryGrid"></div><div id="galleryEmpty" style="text-align:center;color:#9ca3af;padding:60px 16px">Belum ada foto tersimpan.</div></div>
        <div id="qrView" class="view"><div style="font-size:11px;font-weight:800;letter-spacing:2px;color:#800000">LENSALINK LIVE GALLERY</div><div style="font-size:24px;font-weight:800">Scan QR untuk Download Foto</div><div id="qrBigProj" style="font-size:14px;color:#6b7280">LensaLink Pro</div><div id="qrBigBox"><img id="qrBigImg" alt="QR Tamu"/><div id="qrBigEmpty">QR Code belum aktif.</div></div></div>
        <div id="lightbox"><img id="lbImg" alt="Preview"/><div><a id="lbDl" class="lbBtn primary" download="photo.jpg" href="#">Download JPG</a> <button id="lbClose" class="lbBtn" type="button">Tutup</button></div></div>
        <script>
        var lastId='',lastGalKey='',activeTab='live',pollBusy=false,galBusy=false;
        var photo=document.getElementById('photo'),empty=document.getElementById('empty'),qrCard=document.getElementById('qrCard'),qrImg=document.getElementById('qrImg'),qrBigImg=document.getElementById('qrBigImg'),qrBigEmpty=document.getElementById('qrBigEmpty'),projTitle=document.getElementById('projTitle'),qrBigProj=document.getElementById('qrBigProj'),navCount=document.getElementById('navCount'),galCount=document.getElementById('galleryCount'),galGrid=document.getElementById('galleryGrid'),galEmpty=document.getElementById('galleryEmpty'),lb=document.getElementById('lightbox'),lbImg=document.getElementById('lbImg'),lbDl=document.getElementById('lbDl');
        document.getElementById('lbClose').onclick=function(){lb.classList.remove('open');};
        lb.onclick=function(e){if(e.target===lb)lb.classList.remove('open');};
        function switchTab(t){activeTab=t;document.querySelectorAll('.navBtn').forEach(function(b){b.classList.toggle('active',b.getAttribute('data-tab')===t);});document.getElementById('liveView').classList.toggle('active',t==='live');document.getElementById('galleryView').classList.toggle('active',t==='gallery');document.getElementById('qrView').classList.toggle('active',t==='qr');if(t==='gallery')loadGallery(true);}
        document.querySelectorAll('.navBtn').forEach(function(b){b.onclick=function(){switchTab(b.getAttribute('data-tab'));};});
        function loadGallery(force){if(galBusy&&!force)return;galBusy=true;fetch('/gallery.json?t='+Date.now(),{cache:'no-store'}).then(function(r){return r.json();}).then(function(items){var key=items.map(function(x){return x.id;}).join(',');if(!force&&key===lastGalKey)return;lastGalKey=key;galCount.textContent=items.length+' foto';navCount.textContent=items.length>0?'('+items.length+')':'';if(!items.length){galGrid.innerHTML='';galEmpty.style.display='block';return;}galEmpty.style.display='none';galGrid.innerHTML='';items.forEach(function(it){var box=document.createElement('div');box.className='gItem';var im=document.createElement('img');im.loading='lazy';im.src='/photo/'+encodeURIComponent(it.id);var nm=document.createElement('div');nm.className='gName';nm.textContent=(it.project?('['+it.project+'] '):'')+(it.name||it.id);box.appendChild(im);box.appendChild(nm);box.onclick=function(){var u='/photo/'+encodeURIComponent(it.id);lbImg.src=u;lbDl.href=u;lbDl.download=(it.name||'foto.jpg');lb.classList.add('open');};galGrid.appendChild(box);});}).catch(function(){}).finally(function(){galBusy=false;});}
        function poll(){if(pollBusy)return;pollBusy=true;fetch('/state.json?t='+Date.now(),{cache:'no-store'}).then(function(r){return r.json();}).then(function(s){if(s.projectName){projTitle.textContent=s.projectName;qrBigProj.textContent='Projek: '+s.projectName;}if(typeof s.galleryCount==='number'){navCount.textContent=s.galleryCount>0?'('+s.galleryCount+')':'';}if(s.hasPhoto&&s.photoId&&s.photoId!==lastId){lastId=s.photoId;var img=new Image();img.onload=function(){photo.src=img.src;photo.style.display='block';empty.style.display='none';};img.src='/latest.jpg?v='+encodeURIComponent(s.photoId);if(activeTab==='gallery')loadGallery(true);}else if(!s.hasPhoto){photo.style.display='none';empty.style.display='block';lastId='';}if(s.hasQr){var q='/qr.png?v='+encodeURIComponent(s.qrVersion||'1');if(qrImg.src.indexOf(q)<0){qrImg.src=q;qrBigImg.src=q;}qrCard.style.display='block';qrBigImg.style.display='block';qrBigEmpty.style.display='none';}else{qrCard.style.display='none';qrBigImg.style.display='none';qrBigEmpty.style.display='block';}}).catch(function(){}).finally(function(){pollBusy=false;});}
        poll();loadGallery(true);setInterval(poll,500);setInterval(function(){if(activeTab==='gallery')loadGallery(false);},1500);
        </script></body></html>
        """
    }

    private func sendHttpResponse(_ conn: NWConnection, status: String, contentType: String, body: Data) {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Cache-Control: no-store, no-cache, must-revalidate\r\n"
        header += "Access-Control-Allow-Origin: *\r\n"
        header += "Connection: close\r\n\r\n"
        var packet = Data(header.utf8)
        packet.append(body)
        conn.send(content: packet, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    private func handleHttpConnection(_ conn: NWConnection) {
        conn.start(queue: ioQueue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, error in
            guard let self = self else { conn.cancel(); return }
            if error != nil || data == nil || data!.isEmpty {
                conn.cancel()
                return
            }
            let text = String(decoding: data!, as: UTF8.self)
            let firstLine = text.components(separatedBy: "\r\n").first ?? ""
            let parts = firstLine.split(separator: " ")
            let method = parts.count >= 1 ? String(parts[0]).uppercased() : "GET"
            let fullPath = parts.count >= 2 ? String(parts[1]) : "/"
            let path = fullPath.components(separatedBy: "?").first ?? "/"

            if method == "OPTIONS" {
                self.sendHttpResponse(conn, status: "204 No Content", contentType: "text/plain", body: Data())
                return
            }

            if path == "/state.json" {
                self.stateLock.lock()
                let json = "{\"photoId\":\"\(self.jsonEscape(self.tvPhotoId))\",\"photoName\":\"\(self.jsonEscape(self.tvPhotoName))\",\"projectName\":\"\(self.jsonEscape(self.tvProjectName))\",\"folderUrl\":\"\(self.jsonEscape(self.tvFolderUrl))\",\"qrVersion\":\"\(self.jsonEscape(self.tvQrVersion))\",\"hasPhoto\":\(!(self.tvPhotoBytes?.isEmpty ?? true)),\"hasQr\":\(!(self.tvQrBytes?.isEmpty ?? true)),\"galleryCount\":\(self.tvGallery.count)}"
                self.stateLock.unlock()
                self.sendHttpResponse(conn, status: "200 OK", contentType: "application/json; charset=utf-8", body: Data(json.utf8))
            } else if path == "/gallery.json" {
                self.sendHttpResponse(conn, status: "200 OK", contentType: "application/json; charset=utf-8", body: Data(self.buildTvGalleryJson().utf8))
            } else if path.hasPrefix("/photo/") {
                let rawId = String(path.dropFirst("/photo/".count))
                let pid = rawId.removingPercentEncoding ?? rawId
                self.stateLock.lock()
                let item = self.tvGallery.first { $0.id == pid }
                self.stateLock.unlock()
                if let item = item, let img = try? Data(contentsOf: self.tvGalleryDir.appendingPathComponent(item.fileName)) {
                    self.sendHttpResponse(conn, status: "200 OK", contentType: item.mime, body: img)
                } else {
                    self.sendHttpResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                }
            } else if path == "/latest.jpg" {
                self.stateLock.lock()
                let b = self.tvPhotoBytes
                let m = self.tvPhotoMime
                self.stateLock.unlock()
                if let b = b, !b.isEmpty {
                    self.sendHttpResponse(conn, status: "200 OK", contentType: m, body: b)
                } else {
                    self.sendHttpResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                }
            } else if path == "/qr.png" {
                self.stateLock.lock()
                let b = self.tvQrBytes
                self.stateLock.unlock()
                if let b = b, !b.isEmpty {
                    self.sendHttpResponse(conn, status: "200 OK", contentType: "image/png", body: b)
                } else {
                    self.sendHttpResponse(conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                }
            } else {
                self.sendHttpResponse(conn, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(self.buildTvHtml().utf8))
            }
        }
    }

    @objc func startTvServer(_ call: CAPPluginCall) {
        let reqPort = UInt16(max(1024, min(65530, call.getInt("port") ?? 8080)))
        stateLock.lock()
        if let pn = call.getString("projectName") { tvProjectName = pn }
        if let fu = call.getString("folderUrl") { tvFolderUrl = fu }
        if let qrRaw = call.getString("qrBase64"), let qr = decodeDataUrl(qrRaw), !qr.isEmpty {
            tvQrBytes = qr
            tvQrVersion = String(Int64(Date().timeIntervalSince1970 * 1000))
        }
        stateLock.unlock()

        if let pRaw = call.getString("photoBase64"), let pb = decodeDataUrl(pRaw), !pb.isEmpty {
            let pid = call.getString("photoId") ?? String(Int64(Date().timeIntervalSince1970 * 1000))
            let pname = call.getString("photoName") ?? ""
            let pmime = detectMime(pRaw)
            let ts = Int64(call.getDouble("ts") ?? Date().timeIntervalSince1970 * 1000)
            stateLock.lock()
            tvPhotoBytes = pb
            tvPhotoMime = pmime
            tvPhotoId = pid
            tvPhotoName = pname
            let projName = tvProjectName
            stateLock.unlock()
            pushTvGallery(id: pid, name: pname, project: projName, mime: pmime, bytes: pb, ts: ts)
        }

        if tvRunning && tvListener != nil {
            let ip = findLocalIpAddress()
            stateLock.lock()
            let ids = tvGallery.map { $0.id }
            stateLock.unlock()
            call.resolve([
                "running": true,
                "ip": ip,
                "port": Int(tvPort),
                "url": ip.isEmpty ? "" : "http://\(ip):\(tvPort)",
                "galleryCount": ids.count,
                "galleryIds": ids
            ])
            return
        }

        do {
            let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: reqPort)!)
            listener.newConnectionHandler = { [weak self] conn in
                self?.handleHttpConnection(conn)
            }
            listener.start(queue: ioQueue)
            tvListener = listener
            tvPort = reqPort
            tvRunning = true
            let ip = findLocalIpAddress()
            stateLock.lock()
            let ids = tvGallery.map { $0.id }
            stateLock.unlock()
            call.resolve([
                "running": true,
                "ip": ip,
                "port": Int(reqPort),
                "url": ip.isEmpty ? "" : "http://\(ip):\(reqPort)",
                "galleryCount": ids.count,
                "galleryIds": ids
            ])
        } catch {
            call.reject("Gagal menjalankan server Layar TV iOS: \(error.localizedDescription)")
        }
    }

    @objc func stopTvServer(_ call: CAPPluginCall) {
        tvListener?.cancel()
        tvListener = nil
        tvRunning = false
        call.resolve(["running": false])
    }

    @objc func updateTvState(_ call: CAPPluginCall) {
        let galleryOnly = call.getBool("galleryOnly") ?? false
        stateLock.lock()
        let itemProject = call.getString("projectName") ?? tvProjectName
        if !galleryOnly, let pn = call.getString("projectName") { tvProjectName = pn }
        if let fu = call.getString("folderUrl") { tvFolderUrl = fu }
        if call.getBool("clearPhoto") == true {
            tvPhotoBytes = nil
            tvPhotoId = ""
            tvPhotoName = ""
        }
        if let qrRaw = call.getString("qrBase64") {
            if qrRaw.isEmpty {
                tvQrBytes = nil
            } else if let qr = decodeDataUrl(qrRaw), !qr.isEmpty {
                tvQrBytes = qr
                tvQrVersion = String(Int64(Date().timeIntervalSince1970 * 1000))
            }
        }
        stateLock.unlock()

        if call.getBool("clearGallery") == true {
            clearTvGallery()
        }
        if let rid = call.getString("removePhotoId"), !rid.isEmpty {
            removeTvGallery(id: rid)
            stateLock.lock()
            if tvPhotoId == rid {
                tvPhotoBytes = nil
                tvPhotoId = ""
                tvPhotoName = ""
            }
            stateLock.unlock()
        }
        if let raw = call.getString("photoBase64"), !raw.isEmpty, let pb = decodeDataUrl(raw), !pb.isEmpty {
            let pid = call.getString("photoId") ?? String(Int64(Date().timeIntervalSince1970 * 1000))
            let pname = call.getString("photoName") ?? ""
            let pmime = detectMime(raw)
            let ts = Int64(call.getDouble("ts") ?? Date().timeIntervalSince1970 * 1000)
            pushTvGallery(id: pid, name: pname, project: itemProject, mime: pmime, bytes: pb, ts: ts)
            if !galleryOnly {
                stateLock.lock()
                tvPhotoBytes = pb
                tvPhotoMime = pmime
                tvPhotoId = pid
                tvPhotoName = pname
                stateLock.unlock()
            }
        }
        call.resolve(["ok": true, "running": tvRunning])
    }

    // MARK: - Embedded Wi-Fi FTP Server (NWListener)

    private func sendFtpLine(_ conn: NWConnection, _ line: String) {
        conn.send(content: Data((line + "\r\n").utf8), completion: .contentProcessed { _ in })
    }

    private func handleFtpControl(_ conn: NWConnection) {
        var buffer = ""
        var currentFileName = "FTP_\(Int(Date().timeIntervalSince1970)).jpg"
        var pasvListener: NWListener?
        var pasvData = Data()
        var loggedIn = false

        conn.start(queue: ioQueue)
        sendFtpLine(conn, "220 LensaLink Pro iOS FTP Ready")

        func receiveNext() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
                guard let self = self else { conn.cancel(); return }
                if let data = data, !data.isEmpty {
                    buffer += String(decoding: data, as: UTF8.self)
                    while let range = buffer.range(of: "\n") {
                        let rawLine = String(buffer[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                        buffer = String(buffer[range.upperBound...])
                        if rawLine.isEmpty { continue }
                        let parts = rawLine.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                        let cmd = parts.first.map { String($0).uppercased() } ?? ""
                        let arg = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""

                        switch cmd {
                        case "USER":
                            self.sendFtpLine(conn, "331 Password required")
                        case "PASS":
                            if self.ftpPass.isEmpty || arg == self.ftpPass || arg.isEmpty {
                                loggedIn = true
                                self.sendFtpLine(conn, "230 Logged in")
                            } else {
                                self.sendFtpLine(conn, "530 Login incorrect")
                            }
                        case "SYST":
                            self.sendFtpLine(conn, "215 UNIX Type: L8")
                        case "FEAT":
                            self.sendFtpLine(conn, "211-Features:\r\n PASV\r\n UTF8\r\n211 End")
                        case "PWD", "XPWD":
                            self.sendFtpLine(conn, "257 \"/\" is current directory")
                        case "CWD", "XCWD", "CDUP":
                            self.sendFtpLine(conn, "250 Directory changed")
                        case "TYPE", "OPTS", "MODE", "STRU", "NOOP":
                            self.sendFtpLine(conn, "200 OK")
                        case "PASV":
                            pasvListener?.cancel()
                            pasvData = Data()
                            do {
                                let pl = try NWListener(using: .tcp, on: .any)
                                pl.newConnectionHandler = { dConn in
                                    dConn.start(queue: self.ioQueue)
                                    func readData() {
                                        dConn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { chunk, _, done, err in
                                            if let chunk = chunk, !chunk.isEmpty {
                                                pasvData.append(chunk)
                                            }
                                            if done || err != nil {
                                                dConn.cancel()
                                                if !pasvData.isEmpty {
                                                    let bytes = pasvData
                                                    pasvData = Data()
                                                    let mime = currentFileName.lowercased().hasSuffix(".png") ? "image/png" : "image/jpeg"
                                                    let b64 = "data:\(mime);base64," + bytes.base64EncodedString()
                                                    self.notifyListeners("photoCaptured", data: [
                                                        "name": currentFileName,
                                                        "base64": b64,
                                                        "size": bytes.count,
                                                        "source": "ftp-ios"
                                                    ])
                                                    self.sendFtpLine(conn, "226 Transfer complete")
                                                }
                                            } else {
                                                readData()
                                            }
                                        }
                                    }
                                    readData()
                                }
                                pl.stateUpdateHandler = { st in
                                    if case .ready = st, let p = pl.port?.rawValue {
                                        let ip = self.findLocalIpAddress()
                                        let octets = ip.isEmpty ? "127,0,0,1" : ip.replacingOccurrences(of: ".", with: ",")
                                        let p1 = p / 256
                                        let p2 = p % 256
                                        self.sendFtpLine(conn, "227 Entering Passive Mode (\(octets),\(p1),\(p2))")
                                    }
                                }
                                pl.start(queue: self.ioQueue)
                                pasvListener = pl
                            } catch {
                                self.sendFtpLine(conn, "425 Cannot open passive connection")
                            }
                        case "STOR":
                            if !loggedIn && !self.ftpPass.isEmpty {
                                self.sendFtpLine(conn, "530 Not logged in")
                            } else {
                                currentFileName = (arg as NSString).lastPathComponent
                                if currentFileName.isEmpty {
                                    currentFileName = "FTP_\(Int(Date().timeIntervalSince1970)).jpg"
                                }
                                self.sendFtpLine(conn, "150 Ready to receive \(currentFileName)")
                            }
                        case "QUIT":
                            pasvListener?.cancel()
                            self.sendFtpLine(conn, "221 Bye")
                            conn.cancel()
                            return
                        default:
                            self.sendFtpLine(conn, "202 Command ignored")
                        }
                    }
                }
                if isComplete || error != nil {
                    pasvListener?.cancel()
                    conn.cancel()
                } else {
                    receiveNext()
                }
            }
        }
        receiveNext()
    }

    @objc func startFtpServer(_ call: CAPPluginCall) {
        let port = UInt16(max(1024, min(65530, call.getInt("port") ?? 2221)))
        ftpUser = call.getString("user") ?? "lensalink"
        ftpPass = call.getString("pass") ?? "pro2026"
        if ftpRunning && ftpListener != nil {
            let ip = findLocalIpAddress()
            call.resolve(["running": true, "ip": ip, "port": Int(ftpPort)])
            return
        }
        do {
            let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
            listener.newConnectionHandler = { [weak self] conn in
                self?.handleFtpControl(conn)
            }
            listener.start(queue: ioQueue)
            ftpListener = listener
            ftpPort = port
            ftpRunning = true
            let ip = findLocalIpAddress()
            call.resolve(["running": true, "ip": ip, "port": Int(port)])
        } catch {
            call.reject("Gagal menjalankan server FTP iOS: \(error.localizedDescription)")
        }
    }

    @objc func stopFtpServer(_ call: CAPPluginCall) {
        ftpListener?.cancel()
        ftpListener = nil
        ftpRunning = false
        call.resolve(["running": false])
    }
}
