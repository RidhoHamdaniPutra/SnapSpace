import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:intl/intl.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:snapspace/features/user/screens/qr_payment_screen.dart';

class BookingFormScreen extends StatefulWidget {
  final String boothName;
  final String? createdBy;
  final String? bookingId;
  final Map<String, dynamic>? existingData;
  final int? boothPrice;
  final String? boothDuration;

  const BookingFormScreen({
    super.key,
    required this.boothName,
    this.createdBy,
    this.bookingId,
    this.existingData,
    this.boothPrice,
    this.boothDuration,
  });

  @override
  State<BookingFormScreen> createState() => _BookingFormScreenState();
}

class _BookingFormScreenState extends State<BookingFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _namaController = TextEditingController();
  final _dateController = TextEditingController();
  final _timeController = TextEditingController();
  DateTime? _selectedDate;
  TimeOfDay? _selectedTime;
  String _status = 'pending';
  bool _isLoading = false;
  String? _customerCity;
  String? _studioCity;

  int _parseDurationHours(String? raw) {
    if (raw == null) return 1;
    final match = RegExp(r'(\d+)').firstMatch(raw);
    return int.tryParse(match?.group(1) ?? '') ?? 1;
  }

  int _resolveBoothPrice() {
    if (widget.boothPrice != null && widget.boothPrice! > 0) {
      return widget.boothPrice!;
    }
    final existing = widget.existingData?['price'];
    if (existing is num) return existing.toInt();
    return 0;
  }

  int _resolveDurationHours() {
    if (widget.boothDuration != null && widget.boothDuration!.isNotEmpty) {
      return _parseDurationHours(widget.boothDuration);
    }
    final existingDuration = widget.existingData?['durationHours'];
    if (existingDuration is num) return existingDuration.toInt();
    return _parseDurationHours(widget.existingData?['duration'] as String?);
  }

  @override
  void initState() {
    super.initState();
    // ✅ Inisialisasi data locale untuk format tanggal (wajib!)
    initializeDateFormatting('id_ID', null);

    if (widget.existingData != null) {
      _fillExistingData(widget.existingData!);
    } else if (widget.bookingId != null) {
      _loadBookingData();
    }
    // Prefill name field from signed-in user's profile when creating a new booking
    if (widget.existingData == null) {
      _loadProfileName();
    }
    // Muat kota customer dan kota studio untuk validasi lokasi
    _loadLocationData();
  }

  @override
  void dispose() {
    _namaController.dispose();
    _dateController.dispose();
    _timeController.dispose();
    super.dispose();
  }

  Future<void> _loadLocationData() async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return;

      String? customerCity;
      String? studioCity;

      // Ambil kota pelanggan
      final customerDoc = await FirebaseFirestore.instance
          .collection('customers')
          .doc(user.uid)
          .get();
      if (customerDoc.exists) {
        final city = (customerDoc.data()?['city'] as String?) ?? '';
        customerCity = city.isNotEmpty ? city : null;
      }

      // Ambil kota studio dari photobooth_admins
      if (widget.createdBy != null && widget.createdBy!.isNotEmpty) {
        final adminDoc = await FirebaseFirestore.instance
            .collection('photobooth_admins')
            .doc(widget.createdBy)
            .get();
        if (adminDoc.exists) {
          final location = (adminDoc.data()?['location'] as String?) ?? '';
          // Ekstrak nama kota jika lokasi mengandung koma (format: "City, Province")
          String cityName = location;
          if (location.contains(',')) {
            cityName = location.split(',')[0].trim();
          }
          studioCity = cityName.isNotEmpty ? cityName : null;
        }
      }

      if (mounted) {
        setState(() {
          _customerCity = customerCity;
          _studioCity = studioCity;
        });
        // Debug logging
        debugPrint(
          '[BookingForm] Location loaded - Customer: $_customerCity, Studio: $_studioCity, Match: ${_isLocationMatch()}',
        );
      }
    } catch (e) {
      debugPrint('[BookingForm] Location load error: $e');
    }
  }

  String _normalizeCity(String cityName) {
    return cityName
        .toLowerCase()
        .trim()
        // Hapus awalan "Kota" atau "Kabupaten"
        .replaceFirst(RegExp(r'^(kota|kabupaten)\s+', caseSensitive: false), '')
        .trim()
        // Hapus spasi ekstra
        .replaceAll(RegExp(r'\s+'), ' ');
  }

  bool _isLocationMatch() {
    // Jika tidak ada lokasi customer atau studio, izinkan booking
    if (_customerCity == null || _customerCity!.isEmpty) return true;
    if (_studioCity == null || _studioCity!.isEmpty) return true;

    // Bandingkan kota yang sudah dinormalisasi
    final normalizedCustomer = _normalizeCity(_customerCity!);
    final normalizedStudio = _normalizeCity(_studioCity!);

    debugPrint('[BookingForm] Normalized comparison:');
    debugPrint('  Customer: "$_customerCity" -> "$normalizedCustomer"');
    debugPrint('  Studio: "$_studioCity" -> "$normalizedStudio"');
    debugPrint('  Match: ${normalizedCustomer == normalizedStudio}');

    return normalizedCustomer == normalizedStudio;
  }

  Future<Map<String, dynamic>> _validateBookingTime(
    DateTime date,
    TimeOfDay time,
  ) async {
    if (widget.createdBy == null || widget.createdBy!.isEmpty) {
      return {'isValid': true, 'message': ''};
    }

    try {
      final doc = await FirebaseFirestore.instance
          .collection('photobooth_admins')
          .doc(widget.createdBy)
          .get();

      if (!doc.exists) {
        return {'isValid': true, 'message': ''};
      }

      final data = doc.data();
      if (data == null) {
        return {'isValid': true, 'message': ''};
      }

      // Periksa status studio manual
      final status = data['status'] ?? data['isOpen'] ?? data['open'];
      bool isManuallyOpen = true;
      if (status is bool) {
        isManuallyOpen = status;
      } else if (status is String) {
        isManuallyOpen = status.toLowerCase() == 'open';
      }

      if (!isManuallyOpen) {
        return {
          'isValid': false,
          'message': 'Studio sedang tutup. Silakan pilih waktu lain.',
        };
      }

      // Periksa jam operasional
      final operatingHours = data['operatingHours'];
      if (operatingHours == null) {
        return {'isValid': true, 'message': ''};
      }

      final dayNames = [
        'Minggu',
        'Senin',
        'Selasa',
        'Rabu',
        'Kamis',
        'Jumat',
        'Sabtu',
      ];
      final bookingDay = dayNames[date.weekday % 7];

      final daySchedule = operatingHours[bookingDay];
      if (daySchedule == null) {
        return {
          'isValid': false,
          'message':
              'Studio tutup pada hari $bookingDay. Silakan pilih hari lain.',
        };
      }

      final isDayOpen =
          daySchedule['isOpen'] == true || daySchedule['isOpen'] == 'true';
      if (!isDayOpen) {
        return {
          'isValid': false,
          'message':
              'Studio tutup pada hari $bookingDay. Silakan pilih hari lain.',
        };
      }

      // Periksa apakah waktu booking dalam jam operasional
      final openTime = daySchedule['open']?.toString() ?? '09:00';
      final closeTime = daySchedule['close']?.toString() ?? '17:00';

      final openParts = openTime.split(':');
      final closeParts = closeTime.split(':');

      final bookingDateTime = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      );

      final openDateTime = DateTime(
        date.year,
        date.month,
        date.day,
        int.parse(openParts[0]),
        int.parse(openParts[1]),
      );

      var closeDateTime = DateTime(
        date.year,
        date.month,
        date.day,
        int.parse(closeParts[0]),
        int.parse(closeParts[1]),
      );

      // Periksa jika 24 jam (00:00 - 00:00)
      if (openTime == '00:00' && closeTime == '00:00') {
        return {'isValid': true, 'message': ''};
      }

      // Tangani kasus di mana waktu tutup di hari berikutnya (mis. 22:00 - 02:00)
      if (closeDateTime.isBefore(openDateTime)) {
        closeDateTime = closeDateTime.add(const Duration(days: 1));
      }

      if (bookingDateTime.isBefore(openDateTime) ||
          bookingDateTime.isAfter(closeDateTime) ||
          bookingDateTime.isAtSameMomentAs(closeDateTime)) {
        return {
          'isValid': false,
          'message':
              'Jam booking di luar jam operasional. Studio buka pukul $openTime - $closeTime pada hari $bookingDay.',
        };
      }

      return {'isValid': true, 'message': ''};
    } catch (e) {
      return {'isValid': true, 'message': ''};
    }
  }

  Future<Map<String, dynamic>> _checkConflictingBooking(
    String boothName,
    String date,
    String time,
  ) async {
    try {
      // Ambil durasi booth (dalam menit)
      final boothDoc = await FirebaseFirestore.instance
          .collection('booths')
          .where('name', isEqualTo: boothName)
          .limit(1)
          .get();

      int durationMinutes = 60; // default 1 hour
      if (boothDoc.docs.isNotEmpty) {
        final boothData = boothDoc.docs.first.data();
        final duration = boothData['duration'];
        if (duration != null) {
          // duration format could be string or number (in minutes)
          if (duration is int) {
            durationMinutes = duration;
          } else if (duration is String) {
            final parsed = int.tryParse(duration);
            if (parsed != null) {
              durationMinutes = parsed;
            }
          }
        }
      }

      // Parse waktu booking
      final timeParts = time.split(':');
      final bookingHour = int.parse(timeParts[0]);
      final bookingMinute = int.parse(timeParts[1]);

      // Calculate booking end time
      final bookingStart = DateTime(
        DateTime.now().year,
        DateTime.now().month,
        DateTime.now().day,
        bookingHour,
        bookingMinute,
      );
      final bookingEnd = bookingStart.add(Duration(minutes: durationMinutes));

      // Periksa semua booking yang disetujui di booth dan tanggal yang sama
      final conflictingBookings = await FirebaseFirestore.instance
          .collection('bookings')
          .where('boothName', isEqualTo: boothName)
          .where('tanggal', isEqualTo: date)
          .where('status', isEqualTo: 'approved')
          .get();

      for (final doc in conflictingBookings.docs) {
        // Jika mengedit, lewati jika itu booking yang sama
        if (widget.bookingId != null && doc.id == widget.bookingId) {
          continue;
        }

        final docData = doc.data();
        final existingTime = docData['jam']?.toString() ?? '';
        if (existingTime.isEmpty) continue;

        final existingTimeParts = existingTime.split(':');
        final existingHour = int.parse(existingTimeParts[0]);
        final existingMinute = int.parse(existingTimeParts[1]);

        // Ambil durasi booking yang ada
        int existingDurationMinutes = 60; // default
        if (docData['duration'] != null) {
          if (docData['duration'] is int) {
            existingDurationMinutes = docData['duration'] as int;
          } else if (docData['duration'] is String) {
            final parsed = int.tryParse(docData['duration'] as String);
            if (parsed != null) {
              existingDurationMinutes = parsed;
            }
          }
        }

        final existingStart = DateTime(
          DateTime.now().year,
          DateTime.now().month,
          DateTime.now().day,
          existingHour,
          existingMinute,
        );
        final existingEnd = existingStart.add(
          Duration(minutes: existingDurationMinutes),
        );

        // Periksa apakah rentang waktu tumpang tindih
        final hasOverlap =
            (bookingStart.isBefore(existingEnd) ||
                bookingStart.isAtSameMomentAs(existingEnd)) &&
            (bookingEnd.isAfter(existingStart) ||
                bookingEnd.isAtSameMomentAs(existingStart));

        if (hasOverlap) {
          return {
            'hasConflict': true,
            'message':
                'Maaf, jadwal ini sudah dipesan oleh pelanggan lain. Silakan pilih waktu yang berbeda.',
          };
        }
      }

      return {'hasConflict': false, 'message': ''};
    } catch (e) {
      return {'hasConflict': false, 'message': ''};
    }
  }

  Future<void> _loadProfileName() async {
    try {
      // Don't override if existing name already provided (e.g., editing)
      if (_namaController.text.trim().isNotEmpty) return;

      final user = FirebaseAuth.instance.currentUser;
      String? name = user?.displayName;

      if ((name?.isEmpty ?? true) && user?.uid != null) {
        final doc = await FirebaseFirestore.instance
            .collection('users')
            .doc(user!.uid)
            .get();
        name =
            doc.data()?['name'] as String? ??
            doc.data()?['fullName'] as String?;
      }

      if (!mounted) return;
      if (name != null && name.isNotEmpty) {
        setState(() => _namaController.text = name ?? '');
      }
    } catch (_) {
      // abaikan and leave controller as-is
    }
  }

  void _fillExistingData(Map<String, dynamic> data) {
    _namaController.text = data['nama'] ?? '';
    _selectedDate = _parseDate(data['tanggal']);
    _selectedTime = _parseTime(data['jam']);
    _status = data['status'] ?? 'waiting';
    _dateController.text = _selectedDate != null
        ? DateFormat('dd MMMM yyyy', 'id_ID').format(_selectedDate!)
        : '';
    _timeController.text = _selectedTime != null
        ? _selectedTime!.format(context)
        : '';
  }

  Future<void> _loadBookingData() async {
    final doc = await FirebaseFirestore.instance
        .collection('bookings')
        .doc(widget.bookingId)
        .get();
    if (doc.exists) {
      final data = doc.data()!;
      setState(() => _fillExistingData(data));
    }
  }

  DateTime _parseDate(String? dateStr) {
    try {
      return DateFormat('dd-MM-yyyy').parse(dateStr ?? '');
    } catch (_) {
      return DateTime.now();
    }
  }

  TimeOfDay _parseTime(String? timeStr) {
    try {
      final parts = timeStr!.split(':');
      return TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1]));
    } catch (_) {
      return TimeOfDay.now();
    }
  }

  Future<void> _selectDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate ?? DateTime.now(),
      firstDate: DateTime.now(),
      lastDate: DateTime(2026),
      locale: const Locale('id', 'ID'),
    );
    if (picked != null) {
      setState(() {
        _selectedDate = picked;
        _dateController.text = DateFormat(
          'dd MMMM yyyy',
          'id_ID',
        ).format(picked);
      });
      // Validate immediately if time is already selected
      if (_selectedTime != null) {
        final validation = await _validateBookingTime(picked, _selectedTime!);
        if (validation['isValid'] == false) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(validation['message'] as String),
              duration: const Duration(seconds: 4),
              backgroundColor: Colors.orange.shade700,
            ),
          );
        }
      }
    }
  }

  Future<void> _selectTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _selectedTime ?? TimeOfDay.now(),
    );
    if (picked != null) {
      setState(() {
        _selectedTime = picked;
        _timeController.text = picked.format(context);
      });
      // Validate immediately if date is already selected
      if (_selectedDate != null) {
        final validation = await _validateBookingTime(_selectedDate!, picked);
        if (validation['isValid'] == false) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(validation['message'] as String),
              duration: const Duration(seconds: 4),
              backgroundColor: Colors.orange.shade700,
            ),
          );
        }
      }
    }
  }

  Future<void> _saveBooking() async {
    if (!_formKey.currentState!.validate() ||
        _selectedDate == null ||
        _selectedTime == null) {
      return;
    }

    // Validate booking time against studio operating hours
    final validation = await _validateBookingTime(
      _selectedDate!,
      _selectedTime!,
    );
    if (validation['isValid'] == false) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(validation['message'] as String),
          duration: const Duration(seconds: 4),
          backgroundColor: Colors.red.shade700,
        ),
      );
      return;
    }

    setState(() => _isLoading = true);

    final user = FirebaseAuth.instance.currentUser;
    final formattedDate = DateFormat(
      'dd-MM-yyyy',
      'id_ID',
    ).format(_selectedDate!);
    final formattedTime =
        '${_selectedTime!.hour.toString().padLeft(2, '0')}:${_selectedTime!.minute.toString().padLeft(2, '0')}';

    // Periksa konflik booking yang disetujui
    final conflictCheck = await _checkConflictingBooking(
      widget.boothName,
      formattedDate,
      formattedTime,
    );
    if (conflictCheck['hasConflict'] == true) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(conflictCheck['message'] as String),
          duration: const Duration(seconds: 4),
          backgroundColor: Colors.red.shade700,
        ),
      );
      return;
    }

    // Try fetching user's profile to enrich the booking payload
    String? userName;
    String? userEmail = user?.email;
    try {
      if (user?.uid != null) {
        final prof = await FirebaseFirestore.instance
            .collection('users')
            .doc(user!.uid)
            .get();
        userName = prof.data()?['name'];
        userEmail ??= prof.data()?['email'];
      }
    } catch (_) {}

    final price = _resolveBoothPrice();
    final durationHours = _resolveDurationHours();

    if (price <= 0) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Harga booth belum tersedia. Hubungi admin untuk memperbarui harga.',
          ),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final data = {
      'nama': _namaController.text,
      'userId': user?.uid,
      'userName': userName ?? user?.displayName,
      'userEmail': userEmail,
      'boothName': widget.boothName,
      'createdBy': widget.createdBy,
      'tanggal': formattedDate,
      'jam': formattedTime,
      'price': price,
      'durationHours': durationHours,
      'duration': widget.boothDuration ?? widget.existingData?['duration'],
      'payment_status': 'PENDING', // Status pembayaran awal
      // canonical status life-cycle used across app and admin
      'status': 'pending',
      'updatedAt': FieldValue.serverTimestamp(),
    };

    try {
      String bookingId;
      if (widget.bookingId == null) {
        data['createdAt'] = FieldValue.serverTimestamp();
        final docRef = await FirebaseFirestore.instance
            .collection('bookings')
            .add(data);
        bookingId = docRef.id;
      } else {
        bookingId = widget.bookingId!;
        await FirebaseFirestore.instance
            .collection('bookings')
            .doc(widget.bookingId)
            .update(data);
      }

      if (!mounted) return;

      // Tampilkan layar pembayaran QRIS
      final paymentSuccess = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => QrPaymentScreen(bookingId: bookingId),
        ),
      );

      // Jika pembayaran berhasil, perbarui status booking ke confirmed
      if (paymentSuccess == true) {
        await FirebaseFirestore.instance
            .collection('bookings')
            .doc(bookingId)
            .update({
              'status': 'confirmed',
              'payment_status': 'PAID',
              'confirmedAt': FieldValue.serverTimestamp(),
            });

        if (!mounted) return;
        final nav = Navigator.of(context);
        nav.pushReplacement(
          MaterialPageRoute(builder: (_) => const BookingSuccessScreen()),
        );
      } else if (paymentSuccess == false) {
        // Pembayaran dibatalkan/kadaluarsa, tetapi booking masih tersimpan
        if (!mounted) return;
        setState(() => _isLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Pembayaran belum selesai. Booking belum dikonfirmasi.',
            ),
            backgroundColor: Colors.orange,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Gagal menyimpan data: $e')));
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _deleteBooking() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xff1E3A5F),
        title: const Text(
          'Hapus Booking?',
          style: TextStyle(color: Colors.white),
        ),
        content: const Text(
          'Apakah Anda yakin ingin menghapus booking ini?',
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal', style: TextStyle(color: Colors.white)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.white),
            child: const Text(
              'Hapus',
              style: TextStyle(color: Color(0xff1E3A5F)),
            ),
          ),
        ],
      ),
    );

    if (confirm == true && widget.bookingId != null) {
      await FirebaseFirestore.instance
          .collection('bookings')
          .doc(widget.bookingId)
          .delete();

      if (!mounted) return;
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canEdit = _status == 'pending';
    final isNew = widget.bookingId == null;

    return Scaffold(
      appBar: AppBar(
        title: Text(isNew ? 'Booking Baru' : 'Detail Booking'),
        backgroundColor: const Color(0xff4981CF),
        foregroundColor: Colors.white,
        actions: [
          if (!isNew && canEdit)
            IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: _deleteBooking,
            ),
        ],
      ),
      backgroundColor: const Color(0xffE9EEF5),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Form(
          key: _formKey,
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withAlpha(13),
                  blurRadius: 8,
                  offset: const Offset(2, 3),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Form Booking',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _namaController,
                  enabled: canEdit || isNew,
                  decoration: const InputDecoration(labelText: 'Nama Lengkap'),
                  validator: (v) =>
                      v!.isEmpty ? 'Harap isi nama lengkap' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _dateController,
                  readOnly: true,
                  onTap: (canEdit || isNew) ? _selectDate : null,
                  decoration: const InputDecoration(
                    labelText: 'Tanggal',
                    hintText: 'Pilih Tanggal',
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _timeController,
                  readOnly: true,
                  onTap: (canEdit || isNew) ? _selectTime : null,
                  decoration: const InputDecoration(
                    labelText: 'Jam',
                    hintText: 'Pilih Jam',
                  ),
                ),
                const SizedBox(height: 24),
                if (!_isLocationMatch())
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFEBEE),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: const Color(0xFFEF5350),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.error_outline,
                            color: Color(0xFFEF5350),
                            size: 20,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Studio berada di $_studioCity, lokasi Anda di $_customerCity. Anda tidak dapat memesan studio ini.',
                              style: const TextStyle(
                                color: Color(0xFFEF5350),
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ElevatedButton(
                  onPressed:
                      (canEdit || isNew) && !_isLoading && _isLocationMatch()
                      ? _saveBooking
                      : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xff4981CF),
                    minimumSize: const Size(double.infinity, 50),
                  ),
                  child: _isLoading
                      ? const CircularProgressIndicator(color: Colors.white)
                      : Text(
                          !_isLocationMatch()
                              ? 'Tidak dapat memesan (Lokasi berbeda)'
                              : (isNew
                                    ? 'Booking Sekarang'
                                    : (canEdit
                                          ? 'Simpan Perubahan'
                                          : 'Tidak dapat diedit setelah diproses')),
                          style: const TextStyle(
                            fontSize: 16,
                            color: Colors.white,
                          ),
                        ),
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class BookingSuccessScreen extends StatefulWidget {
  const BookingSuccessScreen({super.key});

  @override
  State<BookingSuccessScreen> createState() => _BookingSuccessScreenState();
}

class _BookingSuccessScreenState extends State<BookingSuccessScreen> {
  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(seconds: 2), () {
      if (!mounted) return;
      if (Navigator.canPop(context)) Navigator.pop(context);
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
              Icon(Icons.check_circle, color: Colors.white, size: 100),
              SizedBox(height: 20),
              Text(
                'Booking Berhasil',
                style: TextStyle(fontSize: 22, color: Colors.white),
              ),
              SizedBox(height: 10),
              Text(
                'Terima kasih',
                style: TextStyle(fontSize: 16, color: Colors.white70),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
