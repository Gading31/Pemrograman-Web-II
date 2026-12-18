# Nusantara POS

Nusantara POS adalah aplikasi simulasi Point of Sale (POS) minimarket multi-cabang berbasis web. Aplikasi membantu pengguna mempelajari pengelolaan katalog produk, harga regional, persediaan, distribusi barang, transaksi tunai, shift kasir, dan pelaporan dalam satu ruang kerja.

## Demo aplikasi

- Website: [Nusantara POS](https://nusantara-pos-indonesia.vercel.app)
- Repository: [Gading31/Pemrograman-Web-II](https://github.com/Gading31/Pemrograman-Web-II)
- Video demonstrasi: [Tutorial Penggunaan Nusantara POS (YouTube)](https://youtu.be/ZTjyD_T5CL8)

## Teknologi

- HTML5, CSS3, dan JavaScript (ES Modules)
- LocalStorage dan IndexedDB untuk data simulasi pada browser
- Node.js, Supabase, dan PostgreSQL untuk implementasi backend lokal
- GitHub untuk penyimpanan source code dan Vercel untuk hosting demo

## Cara menjalankan

### Melalui website

1. Buka https://nusantara-pos-indonesia.vercel.app.
2. Klik **Buka Demo Aplikasi**.
3. Masuk menggunakan salah satu akun demo di bawah.

### Melalui source code lokal

1. Unduh ZIP repository atau clone repository GitHub.
2. Ekstrak ZIP, kemudian buka folder proyek di Visual Studio Code.
3. Buka `index.html` sebagai halaman awal. Untuk menjalankan seluruh fitur, gunakan ekstensi Live Server (klik kanan `index.html`, pilih **Open with Live Server**).
4. Klik **Buka Demo Aplikasi** dan masuk menggunakan akun demo.

Alternatif tanpa ekstensi: jika Python 3 tersedia, jalankan `python -m http.server 8000 --bind 127.0.0.1` dari root proyek, kemudian buka `http://127.0.0.1:8000/index.html`.

Membuka file HTML secara langsung dapat menampilkan halaman awal, tetapi browser dapat membatasi JavaScript ES Modules melalui `file://`. Gunakan server HTTP lokal untuk pengalaman lengkap. Demo tidak memerlukan database server atau konfigurasi secret.

## Akun demo

| Peran | Nama pengguna | Kata sandi |
| --- | --- | --- |
| Admin Pusat | `admin.pusat` | `demo-admin-2026` |
| Kasir Jakarta | `kasir.jkt` | `demo-kasir-2026` |

Akun tersebut hanya untuk simulasi, bukan akun autentikasi produksi. Petunjuk akun lainnya tersedia pada halaman login.

## Fitur yang diimplementasikan

| Fitur | Deskripsi |
| --- | --- |
| Dashboard | Ringkasan operasional, penjualan, dan informasi cabang. |
| Login dan peran | Simulasi akses Admin Pusat dan Kasir sesuai peran dan cabang. |
| Master produk | Pengelolaan katalog, kategori, SKU, barcode, dan harga dasar. |
| Harga regional | Pengelolaan aturan harga berdasarkan wilayah. |
| Persediaan | Pengelolaan stok, batch, dan informasi lokasi persediaan. |
| Distribusi | Simulasi alur distribusi barang antar lokasi. |
| POS | Pencarian produk, keranjang, pembayaran tunai, dan perhitungan kembalian. |
| Shift kasir | Pembukaan shift, pencatatan saldo awal, penutupan dan rekonsiliasi kas. |
| Riwayat transaksi | Daftar dan detail transaksi yang tersimpan. |
| Laporan | Ringkasan penjualan, filter laporan, dan ekspor CSV. |
| Pengguna dan pengaturan | Pengelolaan data pengguna dan konfigurasi operasional simulasi. |
| Antarmuka responsif | Tampilan desktop dan mobile serta pilihan tema terang dan gelap. |

## Screenshot

Berikut tampilan aplikasi Nusantara POS dalam Demo Mode pada perangkat desktop dan mobile.

### Desktop

**Halaman login**

![Halaman login Nusantara POS pada desktop](screenshots/login-desktop.webp)

**Dashboard Admin Pusat**

![Dashboard Admin Pusat Nusantara POS pada desktop](screenshots/dashboard-desktop.webp)

### Mobile

| Halaman login | Dashboard Admin Pusat |
| --- | --- |
| <img src="screenshots/login-mobile.webp" alt="Halaman login Nusantara POS pada mobile" width="320"> | <img src="screenshots/dashboard-mobile.webp" alt="Dashboard Admin Pusat Nusantara POS pada mobile" width="320"> |

Data penjualan pada kedua perangkat dapat berbeda karena Demo Mode menyimpan data pada masing-masing browser dan periode laporan yang ditampilkan berbeda.

## Catatan penggunaan

Website publik berjalan dalam Demo Mode dengan data sintetis. Perubahan data disimpan pada browser yang digunakan dan tidak disinkronkan antarperangkat. Transaksi tidak memproses pembayaran nyata. Login dan pembatasan menu pada demo bukan kontrol akses produksi.

Source backend dan migration SQL disertakan dalam repository sebagai implementasi backend lokal. Backend Mode pada hosting publik belum diaktifkan dan memerlukan konfigurasi serta verifikasi deployment tersendiri.
