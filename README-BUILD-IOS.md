# LensaLink Pro — Paket Build iOS v4.7

Paket ini terpisah dari versi Android dan menggunakan plugin **Swift (`Network.framework`)** agar fitur berikut bisa berjalan di iPhone/iPad:
- **UI/UX dioptimalkan untuk iPhone 15 ke atas** (iPhone 15 / 15 Pro / 15 Pro Max / 16 / 16 Pro / 16 Pro Max): *edge-to-edge* `viewport-fit=cover`, *safe area* Dynamic Island & Home Indicator, tab bar *frosted glass*, modal *bottom sheet* dengan *grabber handle*, tipografi SF Pro, dan dukungan `100dvh`.
- **Logo Home Screen iOS diperbaiki**: `ios-plugin/app_icon.png` ditingkatkan menjadi **1024×1024 RGB opaque full-bleed** (tanpa transparansi agar sudut tidak hitam) dan otomatis dipasang ke `Assets.xcassets/AppIcon.appiconset` saat GitHub Actions berjalan.
- **Server HTTP Layar TV** (`NWListener`, port `8080`, tab `Live` | `Galeri` | `QR Code`, galeri tersimpan di disk).
- **Server Wi-Fi FTP** (`NWListener`, port `2221`, menerima foto dari kamera lewat Wi-Fi FTP).
- **Simpan Foto & Poster QR ke Galeri iPhone (`PHPhotoLibrary`)**.

## Catatan Cache Ikon iOS
Setelah memasang `.ipa` versi `v4.7`, jika ikon di Home Screen masih menampilkan cache lama, **hapus aplikasi LensaLink Pro terlebih dahulu**, lalu install ulang `.ipa` terbaru (SpringBoard iOS sering menyimpan cache ikon saat *overwrite*).

## Cara Build `.ipa` Gratis lewat GitHub Actions
1. Buka repositori GitHub khusus iOS Anda (mis. `LensaLink-Pro-iOS`).
2. Unggah seluruh isi ZIP ini (**pastikan `.github/workflows/build-ios-ipa.yml` ikut diperbarui**, dan **jangan menimpa `capacitor.config.json`** jika sudah berisi Client ID Google Anda — cukup ubah `"contentInset": "never"` dan tambahkan `"backgroundColor": "#0A0A0B"`).
3. Buka tab **Actions** → jalankan **Build LensaLink Pro iOS IPA** (`macos-latest`).
4. Unduh hasil artifact **`LensaLinkPro-iOS-v4.7-IPA`** (`LensaLinkPro-iOS-v4.7-unsigned.ipa`).

## Cara Memasang di iPhone
- **Gratis (Sideloadly / AltStore):** Install file `.ipa` menggunakan Apple ID biasa (perlu *refresh* setiap 7 hari).
- **Berbayar (Apple Developer Program):** Re-sign / arsipkan di Xcode untuk distribusi via **TestFlight** tanpa kedaluwarsa 7 hari.
