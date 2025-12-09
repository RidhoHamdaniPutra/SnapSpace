import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'firebase_options.dart';

import 'features/user/screens/splash_screen.dart';
import 'features/user/screens/opening_screen.dart';
import 'core/theme/app_theme.dart';
import 'features/user/screens/main_navigation.dart';
import 'features/admin_system/screens/admin_dashboard.dart';
import 'features/admin_system/screens/system_admin_dashboard.dart';
import 'core/admin_config.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'features/admin_system/screens/admin_verification_screen.dart';
import 'core/location_update_service.dart';

void main() {
  // Pastikan widget binding siap dan jalankan app segera; kami akan
  // menginisialisasi Firebase di dalam widget tree agar dapat menampilkan progress/errors.
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SnapSpaceApp());
}
 
class SnapSpaceApp extends StatefulWidget {
  const SnapSpaceApp({super.key});

  @override
  State<SnapSpaceApp> createState() => _SnapSpaceAppState();
}

class _SnapSpaceAppState extends State<SnapSpaceApp> {
  late Future<FirebaseApp> _firebaseInit;

  @override
  void initState() {
    super.initState();
    _firebaseInit = _ensureFirebaseInitialized();

    // Start location tracking setelah Firebase ready
    _firebaseInit
        .then((_) {
          // Delay tambahan untuk memastikan Auth juga ready
          Future.delayed(const Duration(seconds: 3), () {
            LocationUpdateService().startLocationTracking();
          });
        })
        .catchError((e) {
          print('Firebase init error: $e');
        });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<FirebaseApp>(
      future: _firebaseInit,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          // Placeholder ringan selama Firebase menginisialisasi (mencegah layar putih)
          return const MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Scaffold(
              backgroundColor: Color(0xFFE8EBF2),
              body: Center(
                child: CircularProgressIndicator(color: Colors.blueAccent),
              ),
            ),
          );
        }

        if (snapshot.hasError) {
          // Jika aplikasi default sudah ada, lanjutkan alih-alih memblokir pada error
          if (Firebase.apps.isNotEmpty) {
            return _buildApp();
          }
          // Tampilkan layar error yang dapat dibaca jika Firebase gagal inisialisasi
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Scaffold(
              appBar: AppBar(title: const Text('SnapSpace')),
              body: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Gagal menginisialisasi Firebase',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text('${snapshot.error}'),
                    const SizedBox(height: 24),
                    ElevatedButton(
                      onPressed: () => setState(() {
                        _firebaseInit = _ensureFirebaseInitialized();
                      }),
                      child: const Text('Coba lagi'),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        // Firebase siap: render aplikasi sebenarnya
        return _buildApp();
      },
    );
  }

  Future<FirebaseApp> _ensureFirebaseInitialized() async {
    // Jika Firebase sudah diinisialisasi (misalnya hot reload atau lib lain), gunakan kembali
    if (Firebase.apps.isNotEmpty) {
      return Firebase.app();
    }
    return Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  }

  Widget _buildApp() {
    return MaterialApp(
      title: 'SnapSpace',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('id', 'ID'), Locale('en', 'US')],
      home: const SplashScreen(),
      routes: {
        '/splash': (context) => const SplashScreen(),
        '/opening': (context) => const OpeningScreen(),
        '/main': (context) => const MainNavigation(),
        '/system-admin': (context) => const SystemAdminDashboard(),
        '/admin': (context) => const _AdminGate(),
        // Rute 'act as' Admin - memungkinkan system admin melihat dashboard sebagai role lain
        '/admin/as': (context) {
          // Gerbang rute act-as: hanya email system admin yang dikonfigurasi
          // yang dapat membuka rute ini. Jika pengguna yang tidak sah berhasil menavigasi
          // ke sini, tampilkan layar tidak berwenang.
          final args =
              ModalRoute.of(context)?.settings.arguments
                  as Map<String, dynamic>?;
          final role = (args != null && args['role'] is String)
              ? args['role'] as String
              : 'system_admin';
          final user = FirebaseAuth.instance.currentUser;
          final email = user?.email?.toLowerCase();
          if (email == AdminConfig.systemAdminEmail.toLowerCase()) {
            return AdminDashboard(role: role);
          }
          return const _NotAuthorizedAdminScreen();
        },
        '/admin/verify': (context) => const AdminVerificationScreen(),
      },
      onUnknownRoute: (settings) => MaterialPageRoute(
        builder: (_) => const SplashScreen(),
        settings: const RouteSettings(name: '/'),
      ),
    );
  }
}

// =============== Gerbang Akses Admin ===============
class _AdminGate extends StatelessWidget {
  const _AdminGate();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instance.authStateChanges(),
      builder: (context, authSnap) {
        if (authSnap.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        final user = authSnap.data;
        if (user == null) {
          // Alihkan ke splash alih-alih menampilkan "Akses Ditolak"
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted) {
              Navigator.of(context).pushReplacementNamed('/splash');
            }
          });
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        // Ambil role pengguna dari Firestore. Periksa koleksi system_admins, photobooth_admins,
        // users, dan customers untuk deteksi role.
        return FutureBuilder<List<DocumentSnapshot>>(
          future: Future.wait([
            FirebaseFirestore.instance
                .collection('system_admins')
                .doc(user.uid)
                .get(),
            FirebaseFirestore.instance.collection('users').doc(user.uid).get(),
            FirebaseFirestore.instance
                .collection('photobooth_admins')
                .doc(user.uid)
                .get(),
            FirebaseFirestore.instance
                .collection('customers')
                .doc(user.uid)
                .get(),
          ]),
          builder: (context, snaps) {
            if (snaps.connectionState == ConnectionState.waiting) {
              return const Scaffold(
                body: Center(child: CircularProgressIndicator()),
              );
            }
            final systemAdminDoc = snaps.data != null && snaps.data!.isNotEmpty
                ? snaps.data![0]
                : null;
            final userDoc = snaps.data != null && snaps.data!.length > 1
                ? snaps.data![1]
                : null;
            final photodoc = snaps.data != null && snaps.data!.length > 2
                ? snaps.data![2]
                : null;
            final customerDoc = snaps.data != null && snaps.data!.length > 3
                ? snaps.data![3]
                : null;

            String? role;
            // Periksa system_admins terlebih dahulu (prioritas tertinggi)
            if (systemAdminDoc != null && systemAdminDoc.exists) {
              role =
                  (systemAdminDoc.data() as Map<String, dynamic>?)?['role']
                      as String?;
            }
            if (role == null && photodoc != null && photodoc.exists) {
              role =
                  (photodoc.data() as Map<String, dynamic>?)?['role']
                      as String?;
            }
            if (role == null && userDoc != null && userDoc.exists) {
              role =
                  (userDoc.data() as Map<String, dynamic>?)?['role'] as String?;
            }
            if (role == null && customerDoc != null && customerDoc.exists) {
              role =
                  (customerDoc.data() as Map<String, dynamic>?)?['role']
                      as String?;
            }

            if (role == 'system_admin') {
              return const AdminDashboard(role: 'system_admin');
            }
            if (role == 'photobooth_admin') {
              return const AdminDashboard(role: 'photobooth_admin');
            }

            // Tidak berwenang - alihkan ke splash alih-alih menampilkan layar error
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (context.mounted) {
                Navigator.of(context).pushReplacementNamed('/splash');
              }
            });
            return const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            );
          },
        );
      },
    );
  }
}

class _NotAuthorizedAdminScreen extends StatelessWidget {
  const _NotAuthorizedAdminScreen();

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    final isSignedIn = user != null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Admin'),
        backgroundColor: const Color(0xFF4981CF),
      ),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Akses Ditolak',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            Text(
              isSignedIn
                  ? 'Akun kamu tidak memiliki akses ke panel admin.'
                  : 'Kamu belum login. Silakan login menggunakan akun admin.',
            ),
            const SizedBox(height: 16),
            const Text('Hanya akun berikut yang dapat mengakses:'),
            const SizedBox(height: 8),
            SelectableText(
              'Email: ${AdminConfig.systemAdminEmail}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 24),
            Row(
              children: [
                ElevatedButton.icon(
                  onPressed: () {
                    Navigator.popUntil(context, (r) => r.isFirst);
                    Navigator.pushReplacementNamed(context, '/main');
                  },
                  icon: const Icon(Icons.home_outlined),
                  label: const Text('Ke Beranda'),
                ),
                const SizedBox(width: 12),
                if (isSignedIn)
                  OutlinedButton.icon(
                    onPressed: () async {
                      await FirebaseAuth.instance.signOut();
                      if (context.mounted) {
                        Navigator.popUntil(context, (r) => r.isFirst);
                        Navigator.pushReplacementNamed(context, '/splash');
                      }
                    },
                    icon: const Icon(Icons.logout),
                    label: const Text('Keluar'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// (Overlay badge Admin dihapus sesuai permintaan)
