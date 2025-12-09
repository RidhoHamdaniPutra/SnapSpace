import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geocoding/geocoding.dart';

/// Service untuk update lokasi customer secara real-time
class LocationUpdateService {
  static final LocationUpdateService _instance =
      LocationUpdateService._internal();

  factory LocationUpdateService() {
    return _instance;
  }

  LocationUpdateService._internal();

  bool _isUpdating = false;

  /// Mulai update lokasi customer setiap kali aplikasi dibuka
  Future<void> startLocationTracking() async {
    if (_isUpdating) return;
    _isUpdating = true;

    try {
      // Update sekali saat app start
      await _updateCustomerCity();

      // Optionally: update setiap 5 menit jika user tetap buka aplikasi
      // (Uncomment jika ingin continuous tracking)
      // while (_isUpdating) {
      //   await Future.delayed(const Duration(minutes: 5));
      //   await _updateCustomerCity();
      // }
    } catch (e) {
      print('LocationUpdateService error: $e');
    }
  }

  /// Stop location tracking
  void stopLocationTracking() {
    _isUpdating = false;
  }

  /// Update city customer berdasarkan lokasi real-time
  Future<void> _updateCustomerCity() async {
    try {
      // Wait for Firebase to initialize
      await Future.delayed(const Duration(seconds: 2));

      final user = FirebaseAuth.instance.currentUser;
      if (user == null) {
        print('❌ No user logged in');
        return;
      }

      // Cek permission lokasi
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
        if (permission == LocationPermission.denied) {
          print('Location permission denied');
          return;
        }
      }

      if (permission == LocationPermission.deniedForever) {
        print('Location permission denied forever');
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

      if (placemarks.isEmpty) {
        print('Placemark not found');
        return;
      }

      final placemark = placemarks.first;

      // Untuk Indonesia: subAdministrativeArea = Kota/Kabupaten, locality = Kecamatan, administrativeArea = Provinsi
      // Ambil HANYA nama Kota/Kabupaten
      String cityName =
          placemark.subAdministrativeArea ??
          placemark.locality ??
          placemark.administrativeArea ??
          'Unknown';

      print('📍 Current city detected: $cityName');
      print('📍 Coordinates: ${position.latitude}, ${position.longitude}');

      // Update ke Firestore (HANYA NAMA KOTA)
      await FirebaseFirestore.instance
          .collection('customers')
          .doc(user.uid)
          .set({
            'city': cityName, // Simpan HANYA nama kota/kabupaten
            'latitude': position.latitude,
            'longitude': position.longitude,
            'lastLocationUpdate': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));

      print('✅ Customer city updated: $cityName');
    } catch (e) {
      print('❌ Error updating customer city: $e');
    }
  }
}
