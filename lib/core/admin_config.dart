class AdminConfig {
  // System admin credentials used for bootstrapping only.
  // Untuk produksi, pertimbangkan memindahkan ini ke penyimpanan aman atau konfigurasi jarak jauh.
  static const String systemAdminEmail = 'snapspacelite@gmail.com';
  static const String systemAdminPassword = 'adminku290925';
  // Base URL for Cloud Functions HTTP endpoints (no trailing slash).
  // mis. https://us-central1-YOUR_PROJECT.cloudfunctions.net
  // Set this after you deploy functions, or leave empty to use direct client deletes (may fail if rules deny).
  static const String functionBaseUrl = '';
}
