import 'package:flutter_test/flutter_test.dart';
import 'package:veille_app/util/server_address.dart';

void main() {
  test('validateServerAddress', () {
    expect(validateServerAddress(''), isNotNull);
    expect(validateServerAddress('   '), isNotNull);
    expect(validateServerAddress('ftp://192.168.1.20'), isNotNull);
    expect(validateServerAddress('http://'), isNotNull);
    expect(validateServerAddress('192.168.1.20:8080'), isNull);
    expect(validateServerAddress('https://veille.example.org/'), isNull);
  });

  test('isLocalHost', () {
    for (final host in [
      'localhost', '127.0.0.1', '::1', '10.0.2.2', '192.168.1.20',
      '172.16.0.4', '172.31.255.1', '169.254.3.3', '100.101.102.103',
      'nas.local', 'pc.home.arpa',
    ]) {
      expect(isLocalHost(host), isTrue, reason: host);
    }
    for (final host in [
      '8.8.8.8', '172.32.0.1', '192.169.0.1', '100.128.0.1', 'example.org',
      '1.2.3', '300.1.1.1',
    ]) {
      expect(isLocalHost(host), isFalse, reason: host);
    }
  });

  test('cleartextWarning only for plain HTTP outside the local network', () {
    expect(cleartextWarning('http://192.168.1.20:8080'), isNull);
    expect(cleartextWarning('192.168.1.20:8080'), isNull);
    expect(cleartextWarning('https://veille.example.org'), isNull);
    expect(cleartextWarning('http://veille.example.org'), isNotNull);
    expect(cleartextWarning('veille.example.org'), isNotNull);
    expect(cleartextWarning(''), isNull);
  });
}
