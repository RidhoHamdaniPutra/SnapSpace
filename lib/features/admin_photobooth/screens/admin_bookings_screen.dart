import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:image_picker/image_picker.dart';
import 'package:http/http.dart' as http;

import '../../../core/cloudinary_service.dart';

class AdminBookingsScreen extends StatelessWidget {
  const AdminBookingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final currentUserId = FirebaseAuth.instance.currentUser?.uid;

    if (currentUserId == null) {
      return const Center(child: Text('User tidak ditemukan'));
    }

    // Pertama ambil semua booth milik admin ini
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance
          .collection('booths')
          .where('createdBy', isEqualTo: currentUserId)
          .snapshots(),
      builder: (context, boothSnap) {
        if (boothSnap.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }

        final myBooths = boothSnap.data?.docs ?? [];
        if (myBooths.isEmpty) {
          return const Center(
            child: Text(
              'Anda belum memiliki booth.\nTambahkan booth terlebih dahulu.',
            ),
          );
        }

        // Ambil semua boothId milik admin ini
        final myBoothIds = myBooths.map((doc) => doc.id).toSet();
        final myBoothNames = myBooths
            .map((doc) => (doc.data()['name'] ?? '').toString())
            .toSet();

        // Sekarang ambil bookings
        return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: FirebaseFirestore.instance
              .collection('bookings')
              .orderBy('createdAt', descending: true)
              .snapshots(),
          builder: (context, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }

            final docs = snap.data?.docs ?? [];

            // Filter hanya booking yang boothId atau boothName ada di booth milik admin ini
            final filtered = docs.where((doc) {
              final d = doc.data();
              final rawStatus = (d['status'] ?? 'pending')
                  .toString()
                  .toLowerCase();
              final status = _normalizeStatus(rawStatus);

              // Lewati booking yang ditolak
              if (status == 'rejected') return false;

              // Periksa apakah booking adalah untuk salah satu booth admin ini
              final boothId =
                  d['boothId'] as String? ?? d['boothRef'] as String?;
              final boothName =
                  d['boothName'] as String? ?? d['booth'] as String?;

              // Cocokkan dengan boothId atau boothName
              return (boothId != null && myBoothIds.contains(boothId)) ||
                  (boothName != null && myBoothNames.contains(boothName));
            }).toList();

            if (filtered.isEmpty) {
              return const Center(
                child: Text('Belum ada booking untuk booth Anda.'),
              );
            }

            return ListView.separated(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
              itemCount: filtered.length,
              separatorBuilder: (_, __) => const SizedBox(height: 10),
              itemBuilder: (context, i) {
                final d = filtered[i].data();
                final id = filtered[i].id;
                final boothName = d['boothName'] ?? '-';
                final userName =
                    d['userName'] ?? d['userEmail'] ?? d['userId'] ?? '-';
                final userEmail = d['userEmail'] ?? '';
                final rawStatus = (d['status'] ?? 'pending')
                    .toString()
                    .toLowerCase();
                final status = _normalizeStatus(rawStatus);
                final dateText = d['date'] ?? d['bookingDate'];
                final paymentStatus = d['payment_status']?.toString() ?? '';
                final isPaid = paymentStatus == 'PAID';

                // Label status untuk ditampilkan
                String statusLabel = 'Menunggu Verifikasi';
                Color statusColor = Colors.orange;
                if (status == 'approved') {
                  statusLabel = 'Disetujui';
                  statusColor = Colors.green;
                } else if (status == 'rejected') {
                  statusLabel = 'Ditolak';
                  statusColor = Colors.red;
                } else if (status == 'selesai') {
                  statusLabel = 'Selesai';
                  statusColor = Colors.blue;
                }

                return Card(
                  margin: EdgeInsets.zero,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  elevation: 1,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => _showBookingDialog(context, id, d),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        children: [
                          // Thumbnail gambar Booth
                          FutureBuilder<String?>(
                            future: _getBoothImageUrl(d),
                            builder: (bctx, bsnap) {
                              final url = (bsnap.data ?? '').trim();
                              return ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: SizedBox(
                                  width: 72,
                                  height: 72,
                                  child: url.isNotEmpty
                                      ? Image.network(
                                          url,
                                          fit: BoxFit.cover,
                                          errorBuilder: (ctx, err, st) =>
                                              Image.asset(
                                                'assets/images/default_booth.jpg',
                                                fit: BoxFit.cover,
                                              ),
                                        )
                                      : Image.asset(
                                          'assets/images/default_booth.jpg',
                                          fit: BoxFit.cover,
                                        ),
                                ),
                              );
                            },
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  boothName,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 16,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Row(
                                  children: [
                                    const Icon(
                                      Icons.person,
                                      size: 16,
                                      color: Colors.black87,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        userName,
                                        style: const TextStyle(
                                          color: Colors.black87,
                                          fontSize: 14,
                                          fontWeight: FontWeight.w500,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                                if (userEmail.isNotEmpty) ...[
                                  const SizedBox(height: 2),
                                  Row(
                                    children: [
                                      const SizedBox(width: 22),
                                      Expanded(
                                        child: Text(
                                          userEmail,
                                          style: const TextStyle(
                                            color: Colors.black54,
                                            fontSize: 12,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                                if (dateText != null) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    _formatDateForDisplay(dateText),
                                    style: const TextStyle(
                                      color: Colors.black54,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          // Label Status dan Menu
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: statusColor.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: statusColor.withValues(alpha: 0.3),
                                    width: 1,
                                  ),
                                ),
                                child: Text(
                                  statusLabel,
                                  style: TextStyle(
                                    color: statusColor,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              PopupMenuButton<String>(
                                icon: Icon(
                                  Icons.more_vert,
                                  color: Colors.grey.shade700,
                                  size: 20,
                                ),
                                padding: EdgeInsets.zero,
                                onSelected: (v) async {
                                  if (v != status) {
                                    if (v == 'rejected') {
                                      // Tampilkan dialog untuk memilih alasan penolakan
                                      await _showRejectionReasonDialog(
                                        context,
                                        id,
                                        isPaid, // Pass isPaid untuk trigger refund
                                      );
                                    } else {
                                      await _changeBookingStatus(
                                        context,
                                        id,
                                        v,
                                      );
                                    }
                                  }
                                },
                                itemBuilder: (context) => [
                                  // Jika sudah PAID (approved), hanya tampilkan opsi Ditolak
                                  if (!isPaid) ...[
                                    PopupMenuItem(
                                      value: 'pending',
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.pending_outlined,
                                            size: 20,
                                            color: status == 'pending'
                                                ? Colors.orange
                                                : Colors.grey,
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            'Menunggu Verifikasi',
                                            style: TextStyle(
                                              fontWeight: status == 'pending'
                                                  ? FontWeight.bold
                                                  : FontWeight.normal,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    PopupMenuItem(
                                      value: 'approved',
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.check_circle_outline,
                                            size: 20,
                                            color: status == 'approved'
                                                ? Colors.green
                                                : Colors.grey,
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            'Disetujui',
                                            style: TextStyle(
                                              fontWeight: status == 'approved'
                                                  ? FontWeight.bold
                                                  : FontWeight.normal,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                  // Opsi Tolak selalu ada (bahkan jika sudah PAID akan trigger refund)
                                  PopupMenuItem(
                                    value: 'rejected',
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.cancel_outlined,
                                          size: 20,
                                          color: status == 'rejected'
                                              ? Colors.red
                                              : Colors.grey,
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          'Tolak',
                                          style: TextStyle(
                                            fontWeight: status == 'rejected'
                                                ? FontWeight.bold
                                                : FontWeight.normal,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Future<void> _showRejectionReasonDialog(
    BuildContext context,
    String bookingId,
    bool isPaid,
  ) async {
    const predefinedReasons = [
      'Booth sedang maintenance',
      'Permintaan pembatalan dari customer',
      'Lokasi booth tidak beroperasi',
    ];

    String? selectedReason;
    final customReasonController = TextEditingController();
    bool isCustom = false;

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: const Text('Pilih Alasan Penolakan'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Predefined reasons
                ...predefinedReasons.map(
                  (reason) => RadioListTile<String>(
                    title: Text(reason),
                    value: reason,
                    groupValue: selectedReason,
                    onChanged: (value) {
                      setState(() {
                        selectedReason = value;
                        isCustom = false;
                        customReasonController.clear();
                      });
                    },
                  ),
                ),
                // Custom reason option
                RadioListTile<String>(
                  title: const Text('Lainnya (tulis sendiri)'),
                  value: 'custom',
                  groupValue: isCustom ? 'custom' : selectedReason,
                  onChanged: (value) {
                    setState(() {
                      isCustom = true;
                      selectedReason = null;
                    });
                  },
                ),
                if (isCustom)
                  Padding(
                    padding: const EdgeInsets.only(left: 16, right: 16, top: 8),
                    child: TextField(
                      controller: customReasonController,
                      decoration: InputDecoration(
                        hintText: 'Masukkan alasan penolakan',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      maxLines: 3,
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Batal'),
            ),
            ElevatedButton(
              onPressed: () {
                final reason = isCustom
                    ? customReasonController.text
                    : selectedReason;
                if (reason != null && reason.isNotEmpty) {
                  Navigator.pop(ctx, {'reason': reason, 'isCustom': isCustom});
                }
              },
              child: const Text('Tolak', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );

    if (result != null) {
      await _changeBookingStatus(
        context,
        bookingId,
        'rejected',
        rejectionReason: result['reason'],
        isPaid: isPaid,
      );
    }

    customReasonController.dispose();
  }
}

// Proses refund Xendit otomatis
Future<void> _processXenditRefund(
  String bookingId,
  String invoiceId,
  String reason,
) async {
  try {
    print('Memproses refund untuk invoice: $invoiceId');

    // Ambil konfigurasi Xendit
    final configDoc = await FirebaseFirestore.instance
        .collection('system_config')
        .doc('payment_xendit')
        .get();

    if (!configDoc.exists) {
      throw Exception('Konfigurasi Xendit tidak ditemukan');
    }

    final data = configDoc.data();
    final xenditApiKey = data?['api_key'] as String?;

    if (xenditApiKey == null || xenditApiKey.isEmpty) {
      throw Exception('Kunci API Xendit tidak dikonfigurasi');
    }

    // Xendit API endpoint untuk create refund
    final baseUrl = 'https://api.xendit.co';
    final credentials = base64Encode(utf8.encode('$xenditApiKey:'));

    // Buat refund request
    final refundPayload = {
      'invoice_id': invoiceId,
      'reason': reason,
      'amount': null, // null = refund full amount
    };

    final response = await http.post(
      Uri.parse('$baseUrl/v2/invoices/$invoiceId/refunds'),
      headers: {
        'Authorization': 'Basic $credentials',
        'Content-Type': 'application/json',
      },
      body: jsonEncode(refundPayload),
    );

    if (response.statusCode == 200 || response.statusCode == 201) {
      final result = jsonDecode(response.body);
      print('Refund berhasil: ${result['id']}');

      // Update booking doc dengan refund info
      await FirebaseFirestore.instance
          .collection('bookings')
          .doc(bookingId)
          .set({
            'refund_id': result['id'],
            'refund_status': result['status'],
            'refunded_at': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
    } else {
      print('Refund gagal: ${response.statusCode} - ${response.body}');
      // Tetap lanjutkan rejection meskipun refund gagal
    }
  } catch (e) {
    print('Error processing refund: $e');
    // Tetap lanjutkan rejection meskipun refund gagal
  }
}

Future<void> _changeBookingStatus(
  BuildContext context,
  String id,
  String newStatus, {
  String? rejectionReason,
  bool isPaid = false,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final ref = FirebaseFirestore.instance.collection('bookings').doc(id);
  try {
    if (newStatus == 'rejected') {
      // Jika booking sudah dibayar, proses refund otomatis
      if (isPaid) {
        final bookingDoc = await ref.get();
        final bookingData = bookingDoc.data();
        final xenditInvoiceId = bookingData?['xendit_invoice_id'];

        if (xenditInvoiceId != null) {
          // Trigger refund Xendit
          await _processXenditRefund(
            id,
            xenditInvoiceId,
            rejectionReason ?? 'Dibatalkan oleh admin',
          );
        }
      }

      // Perbarui booking dengan alasan penolakan
      await ref.set({
        'status': 'rejected',
        'rejectionReason': rejectionReason ?? 'Pesanan ditolak oleh admin',
        'payment_status': isPaid ? 'REFUNDED' : 'CANCELLED',
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));

      messenger.showSnackBar(
        SnackBar(
          content: Text(
            isPaid
                ? 'Booking ditolak dan dana dikembalikan. Alasan: $rejectionReason'
                : 'Booking ditolak. Alasan: $rejectionReason',
          ),
        ),
      );
      return;
    }

    // Untuk status lainnya cukup perbarui dokumen
    await ref.set({
      'status': newStatus,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    // Jika disetujui, tolak otomatis booking yang bertentangan
    if (newStatus == 'approved') {
      await _rejectConflictingBookings(id);
    }

    messenger.showSnackBar(
      SnackBar(content: Text('Status diperbarui: $newStatus')),
    );
  } catch (e, st) {
    // Fallback: try to mark rejected if delete failed
    try {
      await ref.set({
        'status': 'rejected',
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (_) {}
    messenger.showSnackBar(
      SnackBar(content: Text('Gagal mengubah status: ${e.toString()}')),
    );
    // abaikan: avoid_print
    print('Failed to change booking $id to $newStatus: $e\n$st');
  }
}

Future<void> _rejectConflictingBookings(String approvedBookingId) async {
  try {
    // Ambil detail booking yang disetujui
    final approvedDoc = await FirebaseFirestore.instance
        .collection('bookings')
        .doc(approvedBookingId)
        .get();

    if (!approvedDoc.exists) return;

    final approvedData = approvedDoc.data();
    if (approvedData == null) return;

    final boothName = approvedData['boothName'];
    final tanggal = approvedData['tanggal'];
    final jam = approvedData['jam'];

    if (boothName == null || tanggal == null || jam == null) return;

    // Ambil durasi booth
    final boothDoc = await FirebaseFirestore.instance
        .collection('booths')
        .where('name', isEqualTo: boothName)
        .limit(1)
        .get();

    int approvedDurationMinutes = 60; // default 1 jam
    if (boothDoc.docs.isNotEmpty) {
      final boothData = boothDoc.docs.first.data();
      final duration = boothData['duration'];
      if (duration != null) {
        if (duration is int) {
          approvedDurationMinutes = duration;
        } else if (duration is String) {
          final parsed = int.tryParse(duration);
          if (parsed != null) {
            approvedDurationMinutes = parsed;
          }
        }
      }
    }

    // Parse waktu booking yang disetujui
    final jamParts = jam.split(':');
    final approvedHour = int.parse(jamParts[0]);
    final approvedMinute = int.parse(jamParts[1]);

    final approvedStart = DateTime(
      DateTime.now().year,
      DateTime.now().month,
      DateTime.now().day,
      approvedHour,
      approvedMinute,
    );
    final approvedEnd = approvedStart.add(
      Duration(minutes: approvedDurationMinutes),
    );

    // Temukan semua booking yang tertunda di booth dan tanggal yang sama
    final conflictingBookings = await FirebaseFirestore.instance
        .collection('bookings')
        .where('boothName', isEqualTo: boothName)
        .where('tanggal', isEqualTo: tanggal)
        .where('status', isEqualTo: 'pending')
        .get();

    // Tolak semua booking yang tumpang tindih dengan waktu booking yang disetujui
    final batch = FirebaseFirestore.instance.batch();
    for (final doc in conflictingBookings.docs) {
      if (doc.id != approvedBookingId) {
        final docData = doc.data();
        final pendingJam = docData['jam']?.toString() ?? '';
        if (pendingJam.isEmpty) continue;

        // Ambil durasi booking yang tertunda
        int pendingDurationMinutes = 60; // default
        if (docData['duration'] != null) {
          if (docData['duration'] is int) {
            pendingDurationMinutes = docData['duration'] as int;
          } else if (docData['duration'] is String) {
            final parsed = int.tryParse(docData['duration'] as String);
            if (parsed != null) {
              pendingDurationMinutes = parsed;
            }
          }
        }

        final pendingJamParts = pendingJam.split(':');
        final pendingHour = int.parse(pendingJamParts[0]);
        final pendingMinute = int.parse(pendingJamParts[1]);

        final pendingStart = DateTime(
          DateTime.now().year,
          DateTime.now().month,
          DateTime.now().day,
          pendingHour,
          pendingMinute,
        );
        final pendingEnd = pendingStart.add(
          Duration(minutes: pendingDurationMinutes),
        );

        // Periksa apakah rentang waktu tumpang tindih
        final hasOverlap =
            (approvedStart.isBefore(pendingEnd) ||
                approvedStart.isAtSameMomentAs(pendingEnd)) &&
            (approvedEnd.isAfter(pendingStart) ||
                approvedEnd.isAtSameMomentAs(pendingStart));

        if (hasOverlap) {
          batch.update(doc.reference, {
            'status': 'rejected',
            'updatedAt': FieldValue.serverTimestamp(),
            'rejectionReason': 'Jadwal sudah dipesan oleh pelanggan lain',
          });
        }
      }
    }

    await batch.commit();
  } catch (e) {
    // Gagal diam-diam - persetujuan utama sudah berhasil
    // abaikan: avoid_print
    print('Gagal menolak booking yang bertentangan: $e');
  }
}

String _normalizeStatus(String s) {
  final v = s.trim().toLowerCase();
  if (v == 'accepted' || v == 'approved') return 'approved';
  if (v == 'declined' || v == 'rejected') return 'rejected';
  return v;
}

String _formatDateForDisplay(dynamic raw) {
  if (raw == null) return '-';

  if (raw is Timestamp) {
    final dt = raw.toDate().toLocal();
    return DateFormat('d MMMM yyyy, HH:mm', 'id').format(dt);
  }

  if (raw is DateTime) {
    return DateFormat('d MMMM yyyy, HH:mm', 'id').format(raw.toLocal());
  }

  final s = raw.toString();
  final parsed = DateTime.tryParse(s);
  if (parsed != null) {
    return DateFormat('d MMMM yyyy, HH:mm', 'id').format(parsed.toLocal());
  }

  return s;
}

/// Uraikan path atau URL ke URL download HTTP yang dapat digunakan.
Future<String?> _resolveStorageUrlIfNeeded(String? path) async {
  if (path == null) return null;
  final p = path.trim();
  if (p.isEmpty) return null;
  if (p.startsWith('http')) return p;
  try {
    // Jika path terlihat seperti gs:// atau URL penyimpanan lengkap, gunakan refFromURL
    if (p.startsWith('gs://') || p.startsWith('https://')) {
      final ref = FirebaseStorage.instance.refFromURL(p);
      return await ref.getDownloadURL();
    }

    // Sebaliknya asumsikan itu adalah path penyimpanan di bawah bucket default
    final ref = FirebaseStorage.instance.ref(p);
    return await ref.getDownloadURL();
  } catch (e) {
    // abaikan error dan kembalikan null untuk fallback ke placeholder
    // abaikan: avoid_print
    print('Gagal menyelesaikan url penyimpanan untuk $path: $e');
    return null;
  }
}

// Coba beberapa nama field yang mungkin umum digunakan untuk gambar booth
String _pickImageFieldFromData(Map<String, dynamic> data) {
  const candidates = <String>[
    'thumbnail',
    'cover',
    'imageUrl',
    'imageURL',
    'image',
    'url',
    'photoUrl',
    'path',
    'storagePath',
    'image_path',
  ];
  for (final key in candidates) {
    final val = data[key];
    if (val is String && val.trim().isNotEmpty) return val.trim();
  }
  const listCandidates = <String>['images', 'photos', 'gallery'];
  for (final key in listCandidates) {
    final val = data[key];
    if (val is List && val.isNotEmpty) {
      final first = val.first;
      if (first is String && first.trim().isNotEmpty) return first.trim();
    }
  }
  return '';
}

/// Ambil URL gambar booth dengan mencari dokumen booth (berdasarkan id atau nama)
Future<String?> _getBoothImageUrl(Map<String, dynamic> booking) async {
  // 1) jika booking secara eksplisit berisi gambar/path/url, lebih suka itu
  final bImg =
      (booking['boothImage'] ?? booking['image'] ?? booking['imageUrl'])
          as String?;
  if (bImg != null && bImg.trim().isNotEmpty) {
    return await _resolveStorageUrlIfNeeded(bImg);
  }

  // 2) coba field boothId atau boothRef
  final boothId =
      booking['boothId'] as String? ?? booking['boothRef'] as String?;
  if (boothId != null && boothId.trim().isNotEmpty) {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('booths')
          .doc(boothId)
          .get();
      if (doc.exists) {
        final data = doc.data() as Map<String, dynamic>;
        final img = _pickImageFieldFromData(data);
        if (img.isNotEmpty) return await _resolveStorageUrlIfNeeded(img);
      }
    } catch (_) {}
  }

  // 3) fallback: coba temukan booth berdasarkan nama
  final boothName = (booking['boothName'] ?? booking['booth'] ?? '').toString();
  if (boothName.isNotEmpty) {
    try {
      final q = await FirebaseFirestore.instance
          .collection('booths')
          .where('name', isEqualTo: boothName)
          .limit(1)
          .get();
      if (q.docs.isNotEmpty) {
        final data = q.docs.first.data();
        final img = _pickImageFieldFromData(data);
        if (img.isNotEmpty) return await _resolveStorageUrlIfNeeded(img);
      }
    } catch (_) {}
  }

  return null;
}

Future<void> _showBookingDialog(
  BuildContext context,
  String id,
  Map<String, dynamic> info,
) async {
  final userPhoto =
      info['userPhoto'] as String? ??
      info['userAvatar'] as String? ??
      FirebaseAuth.instance.currentUser?.photoURL;
  final dateText = info['date'] ?? info['bookingDate'];

  await showDialog<void>(
    context: context,
    builder: (ctx) {
      return _BookingDetailDialog(
        bookingId: id,
        info: info,
        userPhoto: userPhoto,
        dateText: dateText,
      );
    },
  );
}

class _BookingDetailDialog extends StatefulWidget {
  final String bookingId;
  final Map<String, dynamic> info;
  final String? userPhoto;
  final dynamic dateText;

  const _BookingDetailDialog({
    required this.bookingId,
    required this.info,
    this.userPhoto,
    this.dateText,
  });

  @override
  State<_BookingDetailDialog> createState() => _BookingDetailDialogState();
}

class _BookingDetailDialogState extends State<_BookingDetailDialog> {
  List<String> _photoUrls = [];
  bool _isLoadingPhotos = true;
  bool _isUploading = false;
  String? _userPhotoUrl;
  bool _isLoadingUserPhoto = true;

  @override
  void initState() {
    super.initState();
    _loadPhotos();
    _loadUserPhoto();
  }

  Future<void> _loadUserPhoto() async {
    setState(() => _isLoadingUserPhoto = true);
    try {
      // Ambil userId dari info booking
      final userId = widget.info['userId'] as String?;

      if (userId != null && userId.isNotEmpty) {
        // Kueri ke koleksi customers
        final userDoc = await FirebaseFirestore.instance
            .collection('customers')
            .doc(userId)
            .get();

        if (userDoc.exists) {
          final userData = userDoc.data();
          final photoUrl = userData?['photoUrl'] as String?;

          if (photoUrl != null && photoUrl.isNotEmpty) {
            setState(() {
              _userPhotoUrl = photoUrl;
              _isLoadingUserPhoto = false;
            });
            return;
          }
        }
      }

      // Fallback ke widget.userPhoto jika tidak ada di Firestore
      setState(() {
        _userPhotoUrl = widget.userPhoto;
        _isLoadingUserPhoto = false;
      });
    } catch (e) {
      debugPrint('Error memuat foto pengguna: $e');
      setState(() {
        _userPhotoUrl = widget.userPhoto;
        _isLoadingUserPhoto = false;
      });
    }
  }

  Future<void> _loadPhotos() async {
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
            _photoUrls = photos.map((e) => e.toString()).toList();
            _isLoadingPhotos = false;
          });
          return;
        }
      }
      setState(() => _isLoadingPhotos = false);
    } catch (e) {
      setState(() => _isLoadingPhotos = false);
      debugPrint('Error loading photos: $e');
    }
  }

  Future<void> _uploadPhoto() async {
    // Cek apakah booking sudah disetujui
    final status = widget.info['status']?.toString().toLowerCase() ?? 'pending';
    final normalizedStatus = _normalizeStatus(status);

    if (normalizedStatus != 'approved') {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Booking harus disetujui terlebih dahulu sebelum mengirim foto',
            ),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }

    final picker = ImagePicker();
    final picked = await picker.pickImage(source: ImageSource.gallery);

    if (picked == null) return;

    setState(() => _isUploading = true);

    try {
      final url = await CloudinaryService.uploadImage(
        picked.path,
        folder: 'snapspace/booking_results',
      );

      if (url != null) {
        final newPhotos = [..._photoUrls, url];

        await FirebaseFirestore.instance
            .collection('bookings')
            .doc(widget.bookingId)
            .update({
              'photoResults': newPhotos,
              'status': 'selesai',
              'updatedAt': FieldValue.serverTimestamp(),
            });

        setState(() {
          _photoUrls = newPhotos;
          _isUploading = false;
        });

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Foto berhasil diupload dan booking selesai'),
            ),
          );
        }
      } else {
        throw Exception('Upload gagal');
      }
    } catch (e) {
      setState(() => _isUploading = false);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Gagal upload foto: $e')));
      }
    }
  }

  Future<void> _deletePhoto(String url) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hapus Foto'),
        content: const Text('Yakin ingin menghapus foto ini?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      final newPhotos = _photoUrls.where((p) => p != url).toList();

      await FirebaseFirestore.instance
          .collection('bookings')
          .doc(widget.bookingId)
          .update({
            'photoResults': newPhotos,
            'updatedAt': FieldValue.serverTimestamp(),
          });

      setState(() => _photoUrls = newPhotos);

      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Foto berhasil dihapus')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Gagal hapus foto: $e')));
      }
    }
  }

  String _fmt(dynamic v) {
    if (v == null) return '-';
    if (v is Timestamp) return v.toDate().toString();
    return v.toString();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 24),
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Expanded(
                    child: Text(
                      'Informasi Booking',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 18,
                      ),
                    ),
                  ),
                  // Tombol close dialog tetap ada, logout dihapus
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  // Avatar: muat dari koleksi Firestore customers
                  SizedBox(
                    width: 72,
                    height: 72,
                    child: _isLoadingUserPhoto
                        ? CircleAvatar(
                            radius: 36,
                            backgroundColor: const Color(0xFFEEEEEE),
                            child: const CircularProgressIndicator(
                              strokeWidth: 2,
                            ),
                          )
                        : (_userPhotoUrl == null || _userPhotoUrl!.isEmpty)
                        ? CircleAvatar(
                            radius: 36,
                            backgroundColor: const Color(0xFFEEEEEE),
                            backgroundImage: const AssetImage(
                              'assets/images/default_avatar.jpg',
                            ),
                          )
                        : CircleAvatar(
                            radius: 36,
                            backgroundColor: Colors.grey.shade200,
                            backgroundImage: NetworkImage(_userPhotoUrl!),
                            onBackgroundImageError: (_, __) {
                              // Jika error loading, fallback ditangani oleh default
                            },
                            child: null,
                          ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _fmt(
                            widget.info['userName'] ??
                                widget.info['userEmail'] ??
                                '-',
                          ),
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 16,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _fmt(widget.info['userEmail'] ?? '-'),
                          style: TextStyle(color: Colors.grey.shade600),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.grey.shade50,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    FutureBuilder<String?>(
                      future: _getBoothImageUrl(widget.info),
                      builder: (bctx, bsnap) {
                        if (bsnap.connectionState == ConnectionState.waiting) {
                          return Container(
                            width: 68,
                            height: 68,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(8),
                              color: Colors.grey.shade200,
                            ),
                          );
                        }
                        final url = (bsnap.data ?? '').trim();
                        if (url.isNotEmpty) {
                          return ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.network(
                              url,
                              width: 68,
                              height: 68,
                              fit: BoxFit.cover,
                              loadingBuilder: (ctx, child, progress) {
                                if (progress == null) return child;
                                return Container(
                                  width: 68,
                                  height: 68,
                                  alignment: Alignment.center,
                                  child: SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.0,
                                      value: progress.expectedTotalBytes != null
                                          ? progress.cumulativeBytesLoaded /
                                                (progress.expectedTotalBytes ??
                                                    1)
                                          : null,
                                    ),
                                  ),
                                );
                              },
                              errorBuilder: (ctx, err, st) => Image.asset(
                                'assets/images/default_booth.jpg',
                                width: 68,
                                height: 68,
                                fit: BoxFit.cover,
                              ),
                            ),
                          );
                        }
                        // Fallback: gunakan asset default booth jadi ada gambar
                        return ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.asset(
                            'assets/images/default_booth.jpg',
                            width: 68,
                            height: 68,
                            fit: BoxFit.cover,
                          ),
                        );
                      },
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Booth',
                            style: TextStyle(color: Colors.grey, fontSize: 12),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _fmt(widget.info['boothName'] ?? '-'),
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.dateText != null) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _formatDateForDisplay(widget.dateText),
                        style: TextStyle(color: Colors.grey.shade800),
                      ),
                    ),
                  ],
                ),
              ],
              if (widget.info['createdAt'] != null) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Icon(Icons.schedule, size: 18, color: Colors.grey),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Tanggal Pemesanan: ${_formatDateForDisplay(widget.info['createdAt'])}',
                        style: const TextStyle(
                          color: Color.fromARGB(255, 14, 14, 14),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const Divider(height: 32),
              // Bagian Foto Hasil Photobooth
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Foto Hasil Photobooth',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
                  ),
                  if (!_isUploading)
                    Builder(
                      builder: (context) {
                        final status =
                            widget.info['status']?.toString().toLowerCase() ??
                            'pending';
                        final normalizedStatus = _normalizeStatus(status);
                        final isApproved = normalizedStatus == 'approved';

                        return IconButton(
                          icon: const Icon(Icons.add_photo_alternate),
                          color: isApproved
                              ? const Color(0xFF4981CF)
                              : Colors.grey,
                          onPressed: isApproved ? _uploadPhoto : null,
                          tooltip: isApproved
                              ? 'Unggah Foto'
                              : 'Booking harus disetujui dulu',
                        );
                      },
                    )
                  else
                    const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              if (_isLoadingPhotos)
                const Center(
                  child: Padding(
                    padding: EdgeInsets.all(20),
                    child: CircularProgressIndicator(),
                  ),
                )
              else if (_photoUrls.isEmpty)
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Center(
                    child: Column(
                      children: [
                        Icon(
                          Icons.photo_library_outlined,
                          size: 48,
                          color: Colors.grey.shade400,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Belum ada foto hasil photobooth',
                          style: TextStyle(color: Colors.grey.shade600),
                        ),
                      ],
                    ),
                  ),
                )
              else
                SizedBox(
                  height: 120,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _photoUrls.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (context, index) {
                      final url = _photoUrls[index];
                      return Stack(
                        children: [
                          GestureDetector(
                            onTap: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => _FullPhotoView(url: url),
                                ),
                              );
                            },
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(10),
                              child: Image.network(
                                url,
                                width: 120,
                                height: 120,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Container(
                                  width: 120,
                                  height: 120,
                                  color: Colors.grey.shade300,
                                  child: const Icon(Icons.broken_image),
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            top: 4,
                            right: 4,
                            child: GestureDetector(
                              onTap: () => _deletePhoto(url),
                              child: Container(
                                padding: const EdgeInsets.all(4),
                                decoration: BoxDecoration(
                                  color: Colors.red.withValues(alpha: 0.8),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.close,
                                  color: Colors.white,
                                  size: 18,
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FullPhotoView extends StatelessWidget {
  final String url;

  const _FullPhotoView({required this.url});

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
            url,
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
