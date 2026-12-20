# LensaLink Pro — Paket Build iOS v4.6

Paket ini terpisah dari versi Android (`LensaLinkPro-v4.6-AutoAPK.zip`) dan menggunakan plugin **Swift (`Network.framework`)** agar fitur berikut bisa berjalan di iPhone/iPad:
- **UI, Projek, Galeri, QR Code & Auto-Upload Google Drive** (sama persis dengan `v4.6`).
- **Server HTTP Layar TV** (`NWListener`, port `8080`, tab `Live` | `Galeri` | `QR Code`, galeri tersimpan di disk).
- **Server Wi-Fi FTP** (`NWListener`, port `2221`, menerima foto dari kamera lewat Wi-Fi FTP).
- **Simpan Foto & Poster QR ke Galeri iPhone (`PHPhotoLibrary`)**.

## Batasan Penting iOS
1. **Kabel USB OTG (PTP):** Apple membatasi akses raw USB di iOS sehingga koneksi kabel USB PTP seperti Android tidak tersedia bebas — gunakan **mode Wi-Fi FTP** di iPhone.
2. **Background Server:** iOS dapat membekukan server Layar TV/FTP beberapa detik setelah layar dikunci atau aplikasi ditutup. Biarkan aplikasi **tetap terbuka** selama sesi Layar TV / FTP berlangsung.

## Cara Build `.ipa` Gratis lewat GitHub Actions
1. Buat repositori GitHub baru khusus iOS (mis. `LensaLink-Pro-iOS`).
2. Unggah seluruh isi ZIP ini (untuk `.github/workflows/build-ios-ipa.yml`, buat lewat **Add file → Create new file** jika drag-and-drop mengabaikan folder `.github`).
3. *(Opsional untuk Login Google iOS)* Isi `iosClientId` & `serverClientId` di `capacitor.config.json` dengan Client ID dari Google Cloud Console (tipe **iOS** untuk bundle ID `com.lensalink.pro`).
4. Buka tab **Actions** → jalankan **Build LensaLink Pro iOS IPA** (`macos-latest`).
5. Unduh hasil artifact **`LensaLinkPro-iOS-v4.6-IPA`** (`LensaLinkPro-iOS-v4.6-unsigned.ipa`).

## Cara Memasang di iPhone
- **Gratis (Sideloadly / AltStore):** Install file `.ipa` menggunakan Apple ID biasa (perlu *refresh* setiap 7 hari).
- **Berbayar (Apple Developer Program):** Re-sign / arsipkan di Xcode untuk distribusi via **TestFlight** tanpa kedaluwarsa 7 hari.
