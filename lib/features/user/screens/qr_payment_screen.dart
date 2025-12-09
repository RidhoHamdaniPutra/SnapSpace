import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'dart:io';
import 'package:qr_flutter/qr_flutter.dart';
import 'dart:ui' as ui;
import 'package:path_provider/path_provider.dart';
import 'package:flutter/rendering.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart';

class QrPaymentScreen extends StatefulWidget {
  final String bookingId;

  const QrPaymentScreen({required this.bookingId, super.key});

  @override
  State<QrPaymentScreen> createState() => _QrPaymentScreenState();
}

class PaymentSuccessScreen extends StatefulWidget {
  const PaymentSuccessScreen({super.key});

  @override
  State<PaymentSuccessScreen> createState() => _PaymentSuccessScreenState();
}

class _PaymentSuccessScreenState extends State<PaymentSuccessScreen> {
  @override
  void initState() {
    super.initState();
    // Tutup otomatis setelah 5 detik dan kembali ke root
    Future.delayed(const Duration(seconds: 5), () {
      if (!mounted) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        width: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xff6EA8FF), Color(0xffA4C8FF)],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
        ),
        child: const Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.check_circle, color: Colors.white, size: 110),
              SizedBox(height: 24),
              Text(
                'Booking Berhasil',
                style: TextStyle(
                  fontSize: 24,
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
              SizedBox(height: 12),
              Text(
                'Pembayaran telah dikonfirmasi',
                style: TextStyle(fontSize: 16, color: Colors.white70),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QrPaymentScreenState extends State<QrPaymentScreen> {
  String? referenceId;
  String? qrString; // Payload QRIS dari Xendit
  String? qrPayload; // Readable payload untuk render lokal & download
  String? qrImageUrl;
  DateTime? expiresAt;
  bool loading = true;
  String? error;
  int secondsRemaining = 0;
  final GlobalKey _qrKey = GlobalKey(); // Kunci untuk menangkap widget QR
  bool paymentCompleted =
      false; // Tandai jika sudah sukses agar tidak override status
  bool _successScreenShown = false;
  String? xenditInvoiceId; // Untuk polling status Xendit
  bool _isPollingXendit = false; // Flag polling

  @override
  void initState() {
    super.initState();
    _loadOrCreateQrPayment();
    _setupExpirationHandler();
  }

  void _setupExpirationHandler() {
    Future.doWhile(() async {
      if (!mounted || error != null) return false;

      // Check if already expired
      if (expiresAt != null && DateTime.now().isAfter(expiresAt!)) {
        if (mounted && error == null) {
          setState(() => error = 'expired');
          // Wait 2 seconds then navigate back to home
          await Future.delayed(const Duration(seconds: 2));
          if (mounted) {
            Navigator.of(context).popUntil((route) => route.isFirst);
          }
        }
        return false;
      }

      await Future.delayed(const Duration(seconds: 1));
      return true;
    });
  }

  Future<void> _loadOrCreateQrPayment() async {
    try {
      // Ambil booking doc langsung menggunakan bookingId
      final bookingDoc = await FirebaseFirestore.instance
          .collection('bookings')
          .doc(widget.bookingId)
          .get();

      if (!bookingDoc.exists) {
        print('Booking tidak ditemukan');
        setState(() => loading = false);
        return;
      }

      final bookingData = bookingDoc.data()!;
      final expiresAtStr = bookingData['expires_at'];

      // Ambil identitas pembayaran jika sudah pernah dibuat (untuk dibuka dari riwayat)
      referenceId = bookingData['reference_id']?.toString();
      xenditInvoiceId = bookingData['xendit_invoice_id']?.toString();
      final paymentStatus = bookingData['payment_status']
          ?.toString()
          .toUpperCase();

      // Periksa apakah sudah ada QR data di booking
      if (expiresAtStr != null && bookingData['qr_data'] != null) {
        final expiresAtTime = expiresAtStr is Timestamp
            ? expiresAtStr.toDate()
            : DateTime.tryParse(expiresAtStr.toString());

        if (expiresAtTime != null) {
          // QR ada, gunakan yang lama
          setState(() {
            qrString = bookingData['qr_data']?.toString();
            qrPayload = bookingData['qr_data']?.toString();
            expiresAt = expiresAtTime;
            loading = false;
          });

          // Mulai hitung mundur
          _startCountdown();

          // Jika punya invoice Xendit dan status masih menunggu, lanjutkan polling
          if (xenditInvoiceId != null &&
              (paymentStatus == null ||
                  paymentStatus == 'PENDING' ||
                  paymentStatus == 'UNPAID')) {
            _startPollingXenditStatus(
              xenditInvoiceId!,
              referenceId ?? xenditInvoiceId!,
            );
          }

          // Dengarkan status pembayaran secara real-time
          if (referenceId != null) {
            _listenPaymentStatus();
          }
          return;
        }
      }

      // Jika tidak ada QR tersimpan tapi ada invoice & status masih menunggu, tetap lanjutkan polling
      if (xenditInvoiceId != null &&
          (paymentStatus == null ||
              paymentStatus == 'PENDING' ||
              paymentStatus == 'UNPAID')) {
        setState(() {
          loading = false;
        });
        _startPollingXenditStatus(
          xenditInvoiceId!,
          referenceId ?? xenditInvoiceId!,
        );
        if (referenceId != null) _listenPaymentStatus();
        return;
      }

      // Jika belum pernah ada QR, buat yang baru
      await _createQrPayment();
    } catch (e) {
      print('Kesalahan memuat pembayaran: $e');
      // Fallback: buat QR baru
      await _createQrPayment();
    }
  }

  @override
  void dispose() {
    _isPollingXendit = false;
    super.dispose();
  }

  // Parse durasi dengan benar: "15 menit" → 15 menit, "1 jam" → 60 menit
  int _parseDurationMinutes(String? durationText) {
    if (durationText == null || durationText.isEmpty) {
      return 60; // default 1 jam
    }
    final lower = durationText.toLowerCase();
    final regex = RegExp(r'(\d+)');
    final match = regex.firstMatch(lower);
    if (match == null) return 60;
    final number = int.tryParse(match.group(1) ?? '') ?? 1;
    if (lower.contains('jam')) {
      return number * 60; // convert jam to menit
    } else if (lower.contains('menit') || lower.contains('minute')) {
      return number; // already in menit
    }
    return number * 60; // default assume jam
  }

  /// Update lokasi customer real-time saat booking diproses
  Future<void> _updateCustomerCityRealtime() async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return;

      // Check permission lokasi
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.deniedForever ||
          permission == LocationPermission.denied) {
        print('Location permission tidak diberikan');
        return;
      }

      // Ambil lokasi saat ini
      final position = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 10),
      );

      // Reverse geocoding untuk mendapat nama kota
      final placemarks = await placemarkFromCoordinates(
        position.latitude,
        position.longitude,
      );

      if (placemarks.isNotEmpty) {
        final place = placemarks.first;
        // Untuk Indonesia: subAdministrativeArea = Kota/Kabupaten, locality = Kecamatan, administrativeArea = Provinsi
        // Ambil HANYA nama Kota/Kabupaten
        String cityName =
            place.subAdministrativeArea ??
            place.locality ??
            place.administrativeArea ??
            'Unknown';

        // Update customer doc dengan lokasi real-time (HANYA NAMA KOTA)
        await FirebaseFirestore.instance
            .collection('customers')
            .doc(user.uid)
            .set({
              'city': cityName, // Simpan HANYA nama kota/kabupaten
              'latitude': position.latitude,
              'longitude': position.longitude,
              'lastLocationUpdate': FieldValue.serverTimestamp(),
            }, SetOptions(merge: true));

        print('✅ City updated real-time: $cityName');
      }
    } catch (e) {
      print('⚠️ Gagal update city real-time: $e');
      // Jangan throw, lanjutkan pembayaran meskipun update city gagal
    }
  }

  Future<void> _createQrPayment() async {
    try {
      setState(() {
        loading = true;
        error = null;
      });

      // UPDATE CITY REAL-TIME SAAT BOOKING DIPROSES
      await _updateCustomerCityRealtime();

      // Ambil data booking untuk menghitung jumlah pembayaran
      final bookingSnap = await FirebaseFirestore.instance
          .collection('bookings')
          .doc(widget.bookingId)
          .get();

      final bookingData = bookingSnap.data();
      if (bookingData == null) {
        throw Exception('Pemesanan tidak ditemukan');
      }

      // Ambil data customer lengkap dari collection customers
      final currentUser = FirebaseAuth.instance.currentUser;
      String customerEmail = currentUser?.email ?? 'customer@snapspace.local';
      String customerName = bookingData['nama']?.toString() ?? '';
      String customerPhone = '';

      // Coba ambil data lengkap dari customers collection
      if (currentUser != null) {
        try {
          final customerDoc = await FirebaseFirestore.instance
              .collection('customers')
              .doc(currentUser.uid)
              .get();

          if (customerDoc.exists) {
            final customerData = customerDoc.data();
            customerName = customerData?['name']?.toString() ?? customerName;
            customerEmail = customerData?['email']?.toString() ?? customerEmail;
            // Phone tidak ada di customers collection, bisa diabaikan
          }
        } catch (e) {
          print('Gagal mengambil data customer: $e');
        }
      }

      // Ambil waktu pemesanan dibuat (untuk kalkulasi kadaluarsa yang konsisten)
      DateTime bookingCreatedAt = DateTime.now();
      final createdAtField = bookingData['createdAt'];
      if (createdAtField is Timestamp) {
        bookingCreatedAt = createdAtField.toDate();
      } else if (createdAtField is String) {
        bookingCreatedAt = DateTime.tryParse(createdAtField) ?? DateTime.now();
      }

      // Ambil data untuk metadata
      final boothName = bookingData['boothName']?.toString() ?? '';
      final bookingDate =
          bookingData['tanggal']?.toString() ??
          ''; // Field di Firestore adalah 'tanggal'
      final bookingTime =
          bookingData['jam']?.toString() ??
          ''; // Field di Firestore adalah 'jam'

      // Ambil durasi text dari booth (misal "20 menit", "1 jam", dll)
      final durationText = bookingData['duration']?.toString() ?? '';

      // Parse durasi dengan benar (menit)
      final durationMinutes = _parseDurationMinutes(durationText);
      // Konversi ke jam untuk backward compatibility
      int durationHours = (durationMinutes / 60).ceil();

      // Ambil harga yang sudah disimpan
      int price = bookingData['price'] is num
          ? (bookingData['price'] as num).toInt()
          : int.tryParse(bookingData['price']?.toString() ?? '') ?? 0;

      // Jika tidak ada, ambil dari booth
      if (price <= 0 || durationHours <= 0) {
        final createdBy = bookingData['createdBy']?.toString() ?? '';
        if (createdBy.isNotEmpty && boothName.isNotEmpty) {
          final boothQuery = await FirebaseFirestore.instance
              .collection('booths')
              .where('createdBy', isEqualTo: createdBy)
              .where('name', isEqualTo: boothName)
              .limit(1)
              .get();
          if (boothQuery.docs.isNotEmpty) {
            final booth = boothQuery.docs.first.data();
            if (price <= 0) {
              price = booth['price'] is num
                  ? (booth['price'] as num).toInt()
                  : int.tryParse(booth['price']?.toString() ?? '') ?? 0;
            }
            if (durationHours <= 0) {
              durationHours = booth['duration'] != null
                  ? _parseDurationHoursRaw(booth['duration'])
                  : 1;
            }
          }
        }

        if (durationHours <= 0) durationHours = 1;
        if (price <= 0) {
          throw Exception('Harga booking tidak tersedia. Hubungi admin.');
        }

        // Simpan balik ke booking agar konsisten
        await FirebaseFirestore.instance
            .collection('bookings')
            .doc(widget.bookingId)
            .set({
              'price': price,
              'durationHours': durationHours,
            }, SetOptions(merge: true));
      }

      // Hitung amount (1 booking = 1 sesi = harga booth)
      final amount = price;

      // Hasilkan ID referensi unik
      final ref =
          'booking-${widget.bookingId}-${DateTime.now().millisecondsSinceEpoch}';

      // Coba generate Xendit Invoice dengan data pemesanan di QR
      String? xenditInvoiceUrl;
      String? xenditInvoiceId;
      try {
        final xenditResult = await _generateXenditInvoiceWithBookingData(
          bookingId: widget.bookingId,
          customerName: customerName,
          customerEmail: customerEmail,
          customerPhone: customerPhone,
          amount: amount,
          durationHours: durationHours,
          durationMinutes: durationMinutes,
          boothName: boothName,
          bookingDate: bookingDate,
          bookingTime: bookingTime,
          durationText: durationText,
          ref: ref,
        );
        xenditInvoiceUrl = xenditResult['invoiceUrl'];
        xenditInvoiceId = xenditResult['invoiceId'];
      } catch (xenditError) {
        // Jika Xendit gagal, fallback ke local QR dengan booking data
        print('Xendit tidak tersedia: $xenditError');
      }

      // Buat QR data - prioritas Xendit URL, jika gagal gunakan booking data
      final qrData =
          xenditInvoiceUrl ??
          '''
=== PEMESANAN SNAPSPACE ===
ID Pemesanan: ${widget.bookingId}
Nama: $customerName
Booth: $boothName
Tanggal: $bookingDate
Jam: $bookingTime
Durasi: 1 sesi ($durationText)
Harga: Rp ${_formatAmount(amount)}
Status: MENUNGGU
Ref: $ref
'''
              .trim();

      setState(() {
        referenceId = ref;
        qrString =
            qrData; // QR = Xendit URL (jika berhasil) atau booking data (fallback)
        qrPayload = qrData;
        // Kadaluarsa dihitung dari waktu pemesanan dibuat + 5 menit (KONSISTEN)
        expiresAt = bookingCreatedAt.add(Duration(minutes: 5));
        loading = false;
      });

      // Simpan QR data ke booking doc yang sudah ada
      await FirebaseFirestore.instance
          .collection('bookings')
          .doc(widget.bookingId)
          .set({
            'reference_id': ref,
            'qr_data': qrData,
            'amount': amount,
            'payment_status': 'PENDING',
            'payment_channel': xenditInvoiceUrl != null ? 'XENDIT' : 'QR_INFO',
            'xendit_invoice_id': xenditInvoiceId,
            'xendit_invoice_url': xenditInvoiceUrl,
            'expires_at': expiresAt,
            'booking_created_at': bookingCreatedAt,
          }, SetOptions(merge: true));

      // Jika menggunakan Xendit, mulai polling status
      if (xenditInvoiceId != null) {
        _startPollingXenditStatus(xenditInvoiceId, ref);
      }

      // Mulai hitung mundur
      _startCountdown();

      // Dengarkan status pembayaran secara real-time
      if (referenceId != null) {
        _listenPaymentStatus();
      }
    } catch (e) {
      setState(() {
        error = 'Gagal membuat kode QR: $e';
        loading = false;
      });
    }
  }

  void _startCountdown() {
    if (!mounted) return;

    // Set initial countdown
    if (expiresAt != null) {
      final now = DateTime.now();
      final diff = expiresAt!.difference(now).inSeconds;
      if (mounted) {
        setState(() => secondsRemaining = diff > 0 ? diff : 0);
      }
    }

    Future.doWhile(() async {
      if (!mounted) return false;

      final now = DateTime.now();
      if (expiresAt != null) {
        final diff = expiresAt!.difference(now).inSeconds;
        if (diff <= 0) {
          if (mounted) {
            setState(() => secondsRemaining = 0);
          }
          // Jika belum dibayar hingga habis waktu, tandai ditolak
          if (!paymentCompleted && referenceId != null) {
            // Perbarui status booking ke rejected dan payment_status ke EXPIRED
            await _updateBookingStatus(
              status: 'rejected',
              paymentStatus: 'EXPIRED',
              reason: 'Melewati waktu pembayaran',
            );
          }
          return false; // Hentikan hitung mundur
        }
        if (mounted) {
          setState(() => secondsRemaining = diff);
        }
      }

      await Future.delayed(const Duration(seconds: 1));
      return true;
    });
  }

  void _listenPaymentStatus() {
    FirebaseFirestore.instance
        .collection('bookings')
        .doc(widget.bookingId)
        .snapshots()
        .listen((snap) async {
          if (!mounted) return;

          final data = snap.data();
          if (data == null) return;

          final paymentStatus = data['payment_status']
              ?.toString()
              .toUpperCase();
          final bookingStatus = data['status']?.toString();

          print(
            '📱 Payment status update: $paymentStatus, Booking status: $bookingStatus',
          );

          if (paymentStatus == 'PAID' || paymentStatus == 'SUCCEEDED') {
            if (!paymentCompleted) {
              paymentCompleted = true;
              print('✅ Pembayaran berhasil terdeteksi dari listener!');

              // Pastikan status booking juga approved (hanya jika belum)
              if (bookingStatus != 'approved') {
                print(
                  '⚠️ Status masih $bookingStatus, mengupdate ke approved...',
                );
                await FirebaseFirestore.instance
                    .collection('bookings')
                    .doc(widget.bookingId)
                    .set({
                      'status': 'approved',
                      'payment_status': 'PAID',
                      'payment_completed_at': FieldValue.serverTimestamp(),
                      'updatedAt': FieldValue.serverTimestamp(),
                    }, SetOptions(merge: true));
                print('✅ Status berhasil diupdate ke approved dari listener');
              } else {
                print('✅ Status sudah approved, tidak perlu update');
              }

              if (mounted) {
                _showPaymentSuccessScreen();
              }
            }
          } else if (paymentStatus == 'EXPIRED' || paymentStatus == 'FAILED') {
            if (!paymentCompleted) {
              final reason = paymentStatus == 'EXPIRED'
                  ? 'Melewati waktu pembayaran'
                  : 'Pembayaran gagal';
              _updateBookingStatus(
                status: 'rejected',
                paymentStatus: paymentStatus,
                reason: reason,
              );
              setState(() => error = 'Pembayaran $paymentStatus.');
            }
          } else if (paymentStatus == 'PENDING') {
            // Jangan override status approved dengan pending
            if (bookingStatus != 'approved' && bookingStatus != 'rejected') {
              print('📊 Status masih pending');
            }
          }
        });
  }

  Future<void> _updateBookingStatus({
    required String status,
    String? paymentStatus,
    String? reason,
  }) async {
    try {
      final updateData = {
        'status': status,
        'payment_status': paymentStatus ?? status.toUpperCase(),
        'payment_reference_id': referenceId,
        'updatedAt': FieldValue.serverTimestamp(),
        if (reason != null) 'rejectionReason': reason,
        if (status == 'approved') ...{
          'payment_completed_at': FieldValue.serverTimestamp(),
          'paid_at': FieldValue.serverTimestamp(),
        },
      };

      // Selalu gunakan set dengan merge untuk memastikan berhasil
      await FirebaseFirestore.instance
          .collection('bookings')
          .doc(widget.bookingId)
          .set(updateData, SetOptions(merge: true));

      print(
        '✅ Booking status updated: $status, payment: ${paymentStatus ?? status.toUpperCase()}',
      );
    } catch (e) {
      print('❌ Error updating booking status: $e');
      rethrow;
    }
  }

  // Simulasi pembayaran berhasil untuk demo/testing tanpa webhook
  Future<void> _simulatePaymentSuccess() async {
    try {
      if (referenceId == null) return;

      // Konfirmasi dulu
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Simulasi Pembayaran'),
          content: const Text(
            'Ini akan mensimulasikan pembayaran berhasil untuk demo.\n\n'
            'Lanjutkan simulasi?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.green),
              child: const Text(
                'Lanjutkan',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      );

      if (confirm != true) return;

      print('🔧 Simulasi pembayaran dimulai...');
      setState(() => paymentCompleted = true);

      // Update status booking LANGSUNG dengan semua field sekaligus
      await FirebaseFirestore.instance
          .collection('bookings')
          .doc(widget.bookingId)
          .set({
            'status': 'approved', // PENTING: Update ke approved
            'payment_status': 'PAID',
            'paid_at': FieldValue.serverTimestamp(),
            'payment_completed_at': FieldValue.serverTimestamp(),
            'payment_reference_id': referenceId,
            'simulated': true,
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));

      print('✅ Status pemesanan diperbarui ke APPROVED');
      print('📋 ID Pemesanan: ${widget.bookingId}');
      print('✅ Payment status: PAID');

      // Tunggu sebentar ensure Firestore selesai update sebelum show success screen
      await Future.delayed(const Duration(milliseconds: 800));

      // Tampilkan success screen
      if (!mounted) return;
      _showPaymentSuccessScreen();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Gagal simulasi: $e')));
    }
  }

  // Update Xendit invoice status ke PAID via callback simulation
  void _showPaymentSuccessScreen() {
    if (_successScreenShown) return;
    _successScreenShown = true;

    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const PaymentSuccessScreen()));
  }

  String _formatCountdown(int seconds) {
    final minutes = seconds ~/ 60;
    final secs = seconds % 60;
    return '$minutes:${secs.toString().padLeft(2, '0')}';
  }

  String _formatAmount(num amount) {
    return amount.toStringAsFixed(0);
  }

  int _parseDurationHoursRaw(dynamic raw) {
    if (raw == null) return 1;
    final match = RegExp(r'(\d+)').firstMatch(raw.toString());
    return int.tryParse(match?.group(1) ?? '') ?? 1;
  }

  Future<void> _downloadQr() async {
    try {
      if (qrString == null || qrString!.isEmpty) {
        throw Exception('QR belum tersedia');
      }

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Mengunduh QR...'),
          duration: Duration(seconds: 2),
        ),
      );

      // Tangkap widget QR dari layar
      final boundary =
          _qrKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) {
        throw Exception('QR widget tidak ditemukan');
      }

      final image = await boundary.toImage(pixelRatio: 3.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      final bytes = byteData?.buffer.asUint8List();

      if (bytes == null) {
        throw Exception('Gagal mengambil gambar QR');
      }

      // Gunakan path yang sama seperti download foto
      Directory? directory;
      if (Platform.isAndroid) {
        directory = Directory('/storage/emulated/0/Download');
        if (!await directory.exists()) {
          directory = await getExternalStorageDirectory();
        }
      } else if (Platform.isIOS) {
        directory = await getApplicationDocumentsDirectory();
      } else {
        directory = await getApplicationDocumentsDirectory();
      }

      if (directory == null) {
        throw Exception('Gagal mengakses folder penyimpanan');
      }

      // Buat nama file
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final fileName =
          'SnapSpace_QR_${referenceId ?? "Payment"}_$timestamp.png';
      final filePath = '${directory.path}/$fileName';
      final file = File(filePath);
      await file.writeAsBytes(bytes);

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('QR berhasil diunduh ke folder Downloads'),
          backgroundColor: Colors.green,
          duration: const Duration(seconds: 3),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Gagal mengunduh QR: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  // Hasilkan Faktur Xendit dengan data pemesanan di QR - DIRECT API CALL
  Future<Map<String, String>> _generateXenditInvoiceWithBookingData({
    required String bookingId,
    required String customerName,
    required String customerEmail,
    required String customerPhone,
    required num amount,
    required int durationHours,
    required int durationMinutes,
    required String boothName,
    required String bookingDate,
    required String bookingTime,
    required String durationText,
    required String ref,
  }) async {
    try {
      // Dapatkan konfigurasi Xendit dari Firestore
      final configDoc = await FirebaseFirestore.instance
          .collection('system_config')
          .doc('payment_xendit')
          .get();

      if (!configDoc.exists) {
        throw Exception(
          'Konfigurasi Xendit tidak ditemukan di system_config/payment_xendit',
        );
      }

      final data = configDoc.data();
      final xenditApiKey = data?['api_key'] as String?;

      if (xenditApiKey == null || xenditApiKey.isEmpty) {
        throw Exception('Kunci API Xendit tidak dikonfigurasi');
      }

      // Gunakan domain utama Xendit (sandbox dan production berada di host yang sama).
      // Domain sandbox kadang gagal di-resolve pada beberapa jaringan/emulator.
      final baseUrl = 'https://api.xendit.co';

      // Siapkan muatan untuk API Faktur Xendit
      // Gunakan durasi yang benar dalam description
      final durationDesc = durationMinutes >= 60
          ? '${(durationMinutes / 60).toStringAsFixed(1)} jam'
          : '$durationMinutes menit';

      // Siapkan customer object dengan data lengkap
      final customerObject = <String, dynamic>{
        'given_names': customerName,
        'email': customerEmail,
      };

      // Tambahkan phone jika ada (tidak wajib)
      if (customerPhone.isNotEmpty) {
        customerObject['mobile_number'] = customerPhone;
      }

      final invoicePayload = {
        'external_id': ref,
        'amount': amount.toInt(),
        'payer_email': customerEmail,
        'description': 'Pemesanan Photobooth - $customerName ($durationDesc)',
        'invoice_duration': 300, // 5 menit
        'customer': customerObject,
        'customer_notification_preference': {
          'invoice_created': ['email'],
          'invoice_reminder': ['email'],
          'invoice_paid': ['email'],
        },
        'items': [
          {
            'name': 'Sesi Photobooth - $boothName',
            'quantity': 1,
            'price': amount.toInt(),
            'category': 'Sesi Photobooth',
          },
        ],
      };

      // Kodekan kunci API untuk Otorisasi Dasar
      final credentials = base64Encode(utf8.encode('$xenditApiKey:'));

      // Panggil Xendit Invoice API secara langsung
      final response = await http.post(
        Uri.parse('$baseUrl/v2/invoices'),
        headers: {
          'Authorization': 'Basic $credentials',
          'Content-Type': 'application/json',
        },
        body: jsonEncode(invoicePayload),
      );

      if (response.statusCode != 200) {
        throw Exception(
          'Xendit API error: ${response.statusCode} - ${response.body}',
        );
      }

      final result = jsonDecode(response.body);
      final invoiceId = result['id'] as String?;
      final invoiceUrl = result['invoice_url'] as String?;

      if (invoiceId == null || invoiceUrl == null) {
        throw Exception(
          'Respons Xendit tidak valid: missing id or invoice_url',
        );
      }

      // Simpan invoice ID untuk polling nanti
      xenditInvoiceId = invoiceId;

      print('Faktur Xendit dibuat: $invoiceId');

      return {'invoiceId': invoiceId, 'invoiceUrl': invoiceUrl};
    } catch (e) {
      // Fallback ke local QR - ini adalah normal behavior
      print('Faktur Xendit gagal, menggunakan QR lokal: $e');
      rethrow;
    }
  }

  // Polling status pembayaran ke API Xendit
  void _startPollingXenditStatus(String invoiceId, String paymentRef) {
    if (_isPollingXendit) return;
    _isPollingXendit = true;

    Future.doWhile(() async {
      if (!mounted || paymentCompleted) return false;

      await Future.delayed(
        const Duration(seconds: 3),
      ); // Polling setiap 3 detik (lebih cepat)

      try {
        // Dapatkan konfigurasi Xendit
        final configDoc = await FirebaseFirestore.instance
            .collection('system_config')
            .doc('payment_xendit')
            .get();

        if (!configDoc.exists) return false;

        final data = configDoc.data();
        final xenditApiKey = data?['api_key'] as String?;

        if (xenditApiKey == null) return false;

        // Gunakan domain utama Xendit agar selalu ter-resolve; dev/live ditentukan oleh API key.
        final baseUrl = 'https://api.xendit.co';

        final credentials = base64Encode(utf8.encode('$xenditApiKey:'));

        // Panggil Xendit get invoice API
        final response = await http.get(
          Uri.parse('$baseUrl/v2/invoices/$invoiceId'),
          headers: {'Authorization': 'Basic $credentials'},
        );

        if (response.statusCode == 200) {
          final result = jsonDecode(response.body);
          final status = result['status'] as String?;

          if (status == 'PAID' || status == 'SETTLED') {
            print('💰 Pembayaran berhasil: $invoiceId (status: $status)');
            paymentCompleted = true;

            // Perbarui Firestore - set payment_status ke PAID dan status ke approved
            await FirebaseFirestore.instance
                .collection('bookings')
                .doc(widget.bookingId)
                .set({
                  'status': 'approved', // PENTING: Update status ke approved
                  'payment_status': 'PAID',
                  'paid_at': FieldValue.serverTimestamp(),
                  'payment_completed_at': FieldValue.serverTimestamp(),
                  'payment_reference_id': referenceId,
                  'updatedAt': FieldValue.serverTimestamp(),
                }, SetOptions(merge: true));

            print('✅ Status booking diupdate ke APPROVED dari polling');

            if (mounted) {
              _showPaymentSuccessScreen();
            }
            return false; // Stop polling
          } else if (status == 'EXPIRED') {
            print('Faktur kadaluarsa: $invoiceId');
            paymentCompleted = true;

            // Update payment_status ke EXPIRED di booking doc yang benar
            await FirebaseFirestore.instance
                .collection('bookings')
                .doc(widget.bookingId)
                .set({
                  'payment_status': 'EXPIRED',
                  'updated_at': FieldValue.serverTimestamp(),
                }, SetOptions(merge: true));

            await _updateBookingStatus(
              status: 'rejected',
              paymentStatus: 'EXPIRED',
              reason: 'Faktur kadaluarsa',
            );
            return false; // Stop polling
          }
        }

        return true; // Continue polling
      } catch (e) {
        print('Kesalahan polling: $e');
        return true; // Continue polling
      }
    });
  }

  // Build expired screen - auto navigate back after delay
  Widget _buildExpiredScreen() {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.schedule, size: 80, color: Colors.orange.shade700),
            const SizedBox(height: 24),
            const Text(
              'Pembayaran kadaluarsa',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            const Text(
              'Kembali ke daftar booking dalam 2 detik...',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: Colors.grey),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Jika kadaluarsa, show expired screen
    if (error != null) {
      return _buildExpiredScreen();
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, dynamic result) {
        if (!didPop) {
          // Kembali ke beranda (pop sampai root/first route)
          Navigator.of(context).popUntil((route) => route.isFirst);
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Pembayaran QRIS'),
          backgroundColor: const Color(0xFF4981CF),
          centerTitle: true,
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () {
              // Kembali ke beranda
              Navigator.of(context).popUntil((route) => route.isFirst);
            },
          ),
        ),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const SizedBox(height: 20),
                    // Kode QR
                    RepaintBoundary(
                      key: _qrKey,
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          border: Border.all(color: Colors.grey),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: qrString != null
                            ? QrImageView(
                                data: qrString!,
                                version: QrVersions.auto,
                                size: 240,
                                backgroundColor: Colors.white,
                                gapless: true,
                              )
                            : const SizedBox(
                                width: 240,
                                height: 240,
                                child: Center(
                                  child: CircularProgressIndicator(),
                                ),
                              ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    ElevatedButton.icon(
                      onPressed: qrString != null ? _downloadQr : null,
                      icon: const Icon(Icons.download),
                      label: const Text('Unduh QR'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF4981CF),
                        foregroundColor: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 12),
                    // Tombol simulasi untuk demo/testing
                    OutlinedButton.icon(
                      onPressed: referenceId != null
                          ? _simulatePaymentSuccess
                          : null,
                      icon: const Icon(
                        Icons.check_circle_outline,
                        color: Colors.white,
                      ),
                      label: const Text(
                        'Simulasi Pembayaran Berhasil (Demo)',
                        style: TextStyle(color: Colors.white),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: Colors.green, width: 2),
                        backgroundColor: Colors.green,
                      ),
                    ),
                    const SizedBox(height: 30),
                    // Hitung mundur
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade100,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.timer, color: Colors.orange),
                          const SizedBox(width: 8),
                          Text(
                            'Kadaluarsa dalam ${_formatCountdown(secondsRemaining)}',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: Colors.orange,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    // Informasi booking
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.blue.shade50,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.qr_code_scanner,
                                size: 20,
                                color: Color(0xFF4981CF),
                              ),
                              const SizedBox(width: 8),
                              const Text(
                                'Cara Pembayaran',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                  color: Color(0xFF4981CF),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'Scan QR untuk Bayar:',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            '1. Buka GoPay/OVO/Dana/ShopeePay/BCA/BNI/Mandiri/BRI\n'
                            '2. Pilih "Scan QR" atau "QRIS"\n'
                            '3. Scan QR di atas\n'
                            '4. Konfirmasi nominal & bayar\n'
                            '5. Booking otomatis confirmed!',
                            style: TextStyle(fontSize: 11, height: 1.4),
                          ),
                          const Divider(height: 20),
                          const Text(
                            'Atau Untuk Demo:',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Colors.green,
                            ),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Tap tombol "Simulasi Pembayaran Berhasil" di atas untuk test tanpa scan real.',
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.green,
                              height: 1.4,
                            ),
                          ),
                          const SizedBox(height: 12),
                          if (referenceId != null)
                            Text(
                              'Ref: $referenceId',
                              style: const TextStyle(
                                fontSize: 10,
                                color: Colors.grey,
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      'Menunggu pembayaran...',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}
