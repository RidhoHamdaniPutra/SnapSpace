import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'edit_booking_screen.dart';
import 'qr_payment_screen.dart';

class DetailBookingScreen extends StatefulWidget {
  final String bookingId;
  final Map<String, dynamic> bookingData;

  const DetailBookingScreen({
    super.key,
    required this.bookingId,
    required this.bookingData,
  });

  @override
  State<DetailBookingScreen> createState() => _DetailBookingScreenState();
}

class _DetailBookingScreenState extends State<DetailBookingScreen> {
  String? _profileName;
  List<String> _photoResults = [];
  bool _isLoadingPhotos = true;
  bool _isPaymentExpired = false;
  bool _isCheckingPayment = true;

  @override
  void initState() {
    super.initState();
    _loadProfileName();
    _loadPhotoResults();
    _checkPaymentExpiry();
  }

  Future<void> _checkPaymentExpiry() async {
    setState(() => _isCheckingPayment = true);
    try {
      final bookingDoc = await FirebaseFirestore.instance
          .collection('bookings')
          .doc(widget.bookingId)
          .get();

      if (!bookingDoc.exists) {
        setState(() {
          _isPaymentExpired = false;
          _isCheckingPayment = false;
        });
        return;
      }

      final currentBookingData = bookingDoc.data()!;
      final currentBookingStatus = currentBookingData['status']
          ?.toString()
          .toLowerCase();

      final paymentsQuery = await FirebaseFirestore.instance
          .collection('payments')
          .where('bookingId', isEqualTo: widget.bookingId)
          .get();

      if (paymentsQuery.docs.isNotEmpty) {
        final sortedDocs = paymentsQuery.docs.toList()
          ..sort((a, b) {
            final aCreated = a.data()['created_at'];
            final bCreated = b.data()['created_at'];
            if (aCreated is Timestamp && bCreated is Timestamp) {
              return bCreated.compareTo(aCreated);
            }
            return 0;
          });

        final paymentData = sortedDocs.first.data();
        final paymentStatus = paymentData['status']?.toString().toUpperCase();
        final expiresAtField = paymentData['expires_at'];

        if (paymentStatus == 'SUCCEEDED' || paymentStatus == 'PAID') {
          setState(() {
            _isPaymentExpired = false;
            _isCheckingPayment = false;
          });
          return;
        }

        if (expiresAtField != null) {
          final expiresAt = expiresAtField is Timestamp
              ? expiresAtField.toDate()
              : DateTime.tryParse(expiresAtField.toString());

          if (expiresAt != null) {
            final isExpired = DateTime.now().isAfter(expiresAt);

            if (isExpired && paymentStatus == 'PENDING') {
              if (currentBookingStatus == 'pending') {
                await FirebaseFirestore.instance
                    .collection('payments')
                    .doc(sortedDocs.first.id)
                    .update({
                      'status': 'EXPIRED',
                      'updated_at': FieldValue.serverTimestamp(),
                    });

                await FirebaseFirestore.instance
                    .collection('bookings')
                    .doc(widget.bookingId)
                    .update({
                      'status': 'rejected',
                      'payment_status': 'EXPIRED',
                      'rejection_reason': 'Melewati waktu pembayaran',
                      'updated_at': FieldValue.serverTimestamp(),
                    });
              }
            }

            setState(() {
              _isPaymentExpired = isExpired;
              _isCheckingPayment = false;
            });
            return;
          }
        }
      }

      setState(() {
        _isPaymentExpired = false;
        _isCheckingPayment = false;
      });
    } catch (e) {
      debugPrint('Error checking payment expiry: $e');
      setState(() {
        _isPaymentExpired = false;
        _isCheckingPayment = false;
      });
    }
  }

  Future<void> _loadPhotoResults() async {
    setState(() => _isLoadingPhotos = true);
    try {
      final doc = await FirebaseFirestore.instance
          .collection('bookings')
          .doc(widget.bookingId)
          .get();

      if (doc.exists) {
        final data = doc.data();
        final photos = data?['photoResults'] as List<dynamic>?;
        if (photos != null) {
          setState(() {
            _photoResults = photos.map((e) => e.toString()).toList();
            _isLoadingPhotos = false;
          });
          return;
        }
      }
      setState(() => _isLoadingPhotos = false);
    } catch (e) {
      setState(() => _isLoadingPhotos = false);
      debugPrint('Error loading photo results: $e');
    }
  }

  Future<void> _loadProfileName() async {
    try {
      String? name;

      final uidFromBooking =
          (widget.bookingData['userId'] ??
                  widget.bookingData['userUid'] ??
                  widget.bookingData['uid'])
              ?.toString();

      if (uidFromBooking != null && uidFromBooking.isNotEmpty) {
        final doc = await FirebaseFirestore.instance
            .collection('users')
            .doc(uidFromBooking)
            .get();
        final data = doc.data();
        name = data?['name'] as String? ?? data?['fullName'] as String?;
      }

      name ??= FirebaseAuth.instance.currentUser?.displayName;
      name ??= (widget.bookingData['nama'] ?? widget.bookingData['name'])
          ?.toString();

      if (!mounted) return;
      setState(() => _profileName = name ?? '-');
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _profileName =
            (widget.bookingData['nama'] ?? widget.bookingData['name'])
                ?.toString() ??
            '-',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DocumentSnapshot>(
      stream: FirebaseFirestore.instance
          .collection('bookings')
          .doc(widget.bookingId)
          .snapshots(),
      builder: (context, snapshot) {
        final bookingData = snapshot.hasData && snapshot.data!.exists
            ? snapshot.data!.data() as Map<String, dynamic>
            : widget.bookingData;

        final nama = (_profileName ?? (bookingData['nama'] ?? '-')).toString();
        final booth = (bookingData['boothName'] ?? '-').toString();
        final tanggal = (bookingData['tanggal'] ?? '-').toString();
        final status = (bookingData['status'] ?? 'pending')
            .toString()
            .toLowerCase();

        final bool isPending = status == 'pending';

        return Scaffold(
          backgroundColor: const Color(0xFFE8EBF2),
          appBar: AppBar(
            backgroundColor: const Color(0xFF4981CF),
            title: const Text(
              'Detail Booking',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
            centerTitle: true,
            elevation: 0,
          ),
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Informasi Booking',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                    color: Color(0xFF333333),
                  ),
                ),
                const SizedBox(height: 15),
                _buildInfoTile(Icons.person, 'Nama User', nama),
                const SizedBox(height: 10),
                _buildInfoTile(Icons.store, 'Booth', booth),
                const SizedBox(height: 10),
                _buildInfoTile(Icons.calendar_month, 'Tanggal', tanggal),
                const SizedBox(height: 10),
                _buildInfoTile(
                  Icons.info,
                  'Status',
                  status == 'pending'
                      ? 'Menunggu'
                      : status == 'approved'
                      ? 'Diterima'
                      : status == 'rejected'
                      ? 'Ditolak'
                      : status == 'completed'
                      ? 'Selesai'
                      : status.toUpperCase(),
                ),

                if (!_isPaymentExpired && !_isCheckingPayment && isPending) ...[
                  const SizedBox(height: 12),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF4981CF),
                      minimumSize: const Size.fromHeight(46),
                    ),
                    onPressed: () async {
                      await Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              QrPaymentScreen(bookingId: widget.bookingId),
                        ),
                      );
                      if (mounted) {
                        await _checkPaymentExpiry();
                      }
                    },
                    icon: const Icon(Icons.qr_code_2, color: Colors.white),
                    label: const Text(
                      'Lihat QR Pembayaran',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],

                if (_isPaymentExpired &&
                    !_isCheckingPayment &&
                    status != 'approved' &&
                    status != 'completed') ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(15),
                    decoration: BoxDecoration(
                      color: Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: Colors.orange.shade200,
                        width: 1,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.access_time_outlined,
                          color: Colors.orange.shade700,
                          size: 24,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Waktu pembayaran telah habis',
                            style: TextStyle(
                              color: Colors.orange.shade900,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                if (status == 'rejected' &&
                    bookingData['rejectionReason'] != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(15),
                    decoration: BoxDecoration(
                      color: Colors.red.shade50,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.red.shade200, width: 1),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.error_outline,
                          color: Colors.red.shade700,
                          size: 24,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Alasan Penolakan:',
                                style: TextStyle(
                                  color: Colors.red.shade900,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                bookingData['rejectionReason'].toString(),
                                style: TextStyle(
                                  color: Colors.red.shade800,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 30),

                if (_isLoadingPhotos)
                  const Center(
                    child: Padding(
                      padding: EdgeInsets.all(20),
                      child: CircularProgressIndicator(),
                    ),
                  )
                else if (_photoResults.isEmpty) ...[
                  const SizedBox.shrink(),
                ] else ...[
                  Column(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(15),
                        decoration: BoxDecoration(
                          color: Colors.green.shade50,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: Colors.green.shade200,
                            width: 1,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.check_circle,
                              color: Colors.green.shade700,
                              size: 24,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                'Foto hasil photobooth sudah tersedia!',
                                style: TextStyle(
                                  color: Colors.green.shade900,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 15),
                      Row(
                        children: [
                          Expanded(
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF4981CF),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 15,
                                ),
                              ),
                              icon: const Icon(
                                Icons.photo_library,
                                color: Colors.white,
                              ),
                              label: const Text(
                                'Lihat Foto',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                              onPressed: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => _PhotoResultsViewScreen(
                                      photoUrls: _photoResults,
                                      bookingId: widget.bookingId,
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.green,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 15,
                                ),
                              ),
                              icon: const Icon(
                                Icons.download,
                                color: Colors.white,
                              ),
                              label: const Text(
                                'Unduh',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                              onPressed: () => _downloadAllPhotos(),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],

                const SizedBox(height: 20),

                if (isPending) ...[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.orangeAccent,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 30,
                            vertical: 12,
                          ),
                        ),
                        icon: const Icon(Icons.edit, color: Colors.white),
                        label: const Text(
                          'Ubah',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        onPressed: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => EditBookingScreen(
                                bookingId: widget.bookingId,
                                bookingData: bookingData,
                              ),
                            ),
                          );
                        },
                      ),
                      const SizedBox(width: 20),
                      ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.redAccent,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 30,
                            vertical: 12,
                          ),
                        ),
                        icon: const Icon(Icons.delete, color: Colors.white),
                        label: const Text(
                          'Hapus',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        onPressed: () => _showDeleteDialog(),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 30),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildInfoTile(IconData icon, String title, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(icon, color: const Color(0xFF4981CF), size: 28),
          const SizedBox(width: 15),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.black54,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: const TextStyle(
                    color: Colors.black,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _showDeleteDialog() {
    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Hapus Booking'),
          content: const Text(
            'Apakah kamu yakin ingin menghapus booking ini? Tindakan ini tidak dapat dibatalkan.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
              ),
              onPressed: () async {
                await FirebaseFirestore.instance
                    .collection('bookings')
                    .doc(widget.bookingId)
                    .delete();

                if (!mounted) return;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  Navigator.of(context).pop();
                  Navigator.of(context).pop();
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Booking berhasil dihapus'),
                      backgroundColor: Colors.redAccent,
                    ),
                  );
                });
              },
              child: const Text('Hapus', style: TextStyle(color: Colors.white)),
            ),
          ],
        );
      },
    );
  }

  Future<void> _downloadAllPhotos() async {
    if (_photoResults.isEmpty) return;

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Mengunduh foto...'),
        duration: Duration(seconds: 2),
      ),
    );

    try {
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
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Gagal mengakses folder penyimpanan'),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }

      int successCount = 0;

      for (int i = 0; i < _photoResults.length; i++) {
        final url = _photoResults[i];
        final response = await http.get(Uri.parse(url));

        if (response.statusCode == 200) {
          final timestamp = DateTime.now().millisecondsSinceEpoch;
          final fileName =
              'SnapSpace_${widget.bookingId}_${i + 1}_$timestamp.jpg';
          final file = File('${directory.path}/$fileName');
          await file.writeAsBytes(response.bodyBytes);
          successCount++;
        }
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '$successCount foto berhasil diunduh ke folder Downloads',
          ),
          backgroundColor: Colors.green,
          duration: const Duration(seconds: 3),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Gagal mengunduh foto: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }
}

class _PhotoResultsViewScreen extends StatelessWidget {
  final List<String> photoUrls;
  final String bookingId;

  const _PhotoResultsViewScreen({
    required this.photoUrls,
    required this.bookingId,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFE8EBF2),
      appBar: AppBar(
        backgroundColor: const Color(0xFF4981CF),
        title: const Text(
          'Foto Hasil Photobooth',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        centerTitle: true,
      ),
      body: photoUrls.isEmpty
          ? const Center(
              child: Text(
                'Belum ada foto',
                style: TextStyle(fontSize: 16, color: Colors.black54),
              ),
            )
          : GridView.builder(
              padding: const EdgeInsets.all(12),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
              ),
              itemCount: photoUrls.length,
              itemBuilder: (context, index) {
                final url = photoUrls[index];
                return ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: GestureDetector(
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => _FullPhotoView(photoUrl: url),
                        ),
                      );
                    },
                    child: Image.network(
                      url,
                      fit: BoxFit.cover,
                      loadingBuilder: (context, child, progress) {
                        if (progress == null) return child;
                        return const Center(child: CircularProgressIndicator());
                      },
                      errorBuilder: (_, __, ___) =>
                          const Icon(Icons.broken_image, color: Colors.grey),
                    ),
                  ),
                );
              },
            ),
    );
  }
}

class _FullPhotoView extends StatelessWidget {
  final String photoUrl;

  const _FullPhotoView({required this.photoUrl});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: Center(
        child: InteractiveViewer(
          child: Image.network(
            photoUrl,
            loadingBuilder: (context, child, loadingProgress) {
              if (loadingProgress == null) return child;
              return const Center(
                child: CircularProgressIndicator(color: Colors.white),
              );
            },
          ),
        ),
      ),
    );
  }
}
