import '../api/api_client.dart';

/// Error message for an unusable server address, or null when it looks right.
String? validateServerAddress(String input) {
  final value = ApiClient.normalizeBaseUrl(input);
  if (value.isEmpty) return "Saisissez l'adresse du serveur.";
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !(uri.scheme == 'http' || uri.scheme == 'https') ||
      uri.host.isEmpty) {
    return 'Adresse invalide. Exemple : http://192.168.1.20:8080';
  }
  return null;
}

/// Whether [host] is this device.
bool isLoopbackHost(String host) {
  final h = host.toLowerCase();
  return h == 'localhost' || h == '::1' || h.startsWith('127.');
}

/// Whether [host] is this device or on a private network (home network,
/// Tailscale), where unencrypted HTTP does not cross the internet.
bool isLocalHost(String host) {
  final h = host.toLowerCase();
  if (isLoopbackHost(h)) return true;
  const suffixes = ['.local', '.lan', '.home', '.internal', '.home.arpa'];
  if (suffixes.any(h.endsWith)) return true;
  final parts = h.split('.');
  if (parts.length != 4) return false;
  final bytes = parts.map(int.tryParse).toList();
  if (bytes.any((b) => b == null || b < 0 || b > 255)) return false;
  final a = bytes[0]!, b = bytes[1]!;
  return a == 10 ||
      (a == 192 && b == 168) ||
      (a == 172 && b >= 16 && b <= 31) ||
      (a == 169 && b == 254) ||
      (a == 100 && b >= 64 && b <= 127);
}

/// Warning for an address whose traffic would cross the internet
/// unencrypted, or null.
String? cleartextWarning(String input) {
  final uri = Uri.tryParse(ApiClient.normalizeBaseUrl(input));
  if (uri == null || uri.scheme != 'http' || uri.host.isEmpty) return null;
  if (isLocalHost(uri.host)) return null;
  return 'Connexion non chiffrée : le mot de passe et vos lectures passeraient '
      'en clair sur Internet. Utilisez https, ou une adresse de votre réseau local.';
}
